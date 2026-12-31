<#
.SYNOPSIS
    KiCad Project Initialization Script (Windows/PowerShell)

.DESCRIPTION
    Interactive script that creates a complete new KiCad project from the
    Template-Project directory. It performs the following steps:

    1.  Collects project metadata from the user (name, board, designer, etc.)
        and the project type (hardware, PlatformIO firmware, ESP-IDF component)
    2.  Scans Template-Project/hardware/ for available PCB templates and lets
        the user select one (project types with hardware only)
    3.  Creates the project directory at the chosen target location
    4.  Copies the full template structure, removes template artefacts and
        applies the project type (firmware profile, workflows, directories)
        and the selected content of the project website (docs/pages.json)
    5.  Applies the selected PCB template and removes unused ones
    6.  Renames all project files from 'Template.*' to '<BoardName>.*'
    7.  Updates KiCad project text variables in the .kicad_pro file
    8.  Updates kibot_main.yaml with project-specific definitions
    9.  Updates all .github/workflows/*.yaml files (branch, board name, etc.)
    10. Prompts for a license selection and downloads the license text
    11. Updates .github/.commit-msg-template with the designer sign-off
    12. Replaces all ${...} placeholders in every text file of the project
    13. Creates AsciiDoc documentation scaffolding in firmware/docs/
    14. Initialises a Git repository with an initial commit
    15. Optionally pushes the repository to GitHub

.PARAMETER KicadLibraryPath
    Path to the KiCad root directory containing Template-Project/.
    Defaults to the KICAD_LIBRARY environment variable.

.EXAMPLE
    .\Scripts\init-project.ps1
    Runs the script interactively.

.EXAMPLE
    "MyProject`nMyBoard`nJohn Doe`njohn.doe@example.com`nhttps://github.com/user/repo`nMyCompany`nmain`nC:\Projects`n1`n1`ny`ny`nMy description`n1`nn" | .\Scripts\init-project.ps1
    Runs the script non-interactively by piping all inputs in order:
      1. Project name
      2. KiCad board name          (default: project name)
      3. Designer name
      4. Designer email
      5. GitHub repository URL     (user and repo extracted automatically)
      6. Company name              (optional, empty = skip)
      7. Main branch name          (default: main)
      8. Target directory          (default: current directory)
      9. Project type selection    (1-4, default: 1)
     10. PCB template selection    (number, project types with hardware only)
     11. Hardware on the website   (Y/n, project types with hardware only)
     12. Software on the website   (Y/n)
     13. Project description       (optional, only if the website is used)
     14. License selection         (1-11)
     15. Push to GitHub now        (y/N)

.NOTES
    Requirements:
      - PowerShell 5.1 or later
      - Git
      - KiCad 10.0 or later
      - KICAD_LIBRARY environment variable set to the KiCad root directory,
        OR the script must be run from inside the KiCad root directory

    Author: GitHub Copilot
    Date:   2026-01-21
#>
# PowerShell Script to Initialize a New KiCad Project

param(
    [string]$KicadLibraryPath = $env:KICAD_LIBRARY
)

# ANSI Color Codes
$ESC = [char]27
$GREEN = "$ESC[32m"
$YELLOW = "$ESC[33m"
$RED = "$ESC[31m"
$BLUE = "$ESC[34m"
$NC = "$ESC[0m"

# Windows PowerShell reads and writes text files with the ANSI code page by default.
# The template files are UTF-8 without BOM, so all text files use these two functions
function Read-TextFile {
    param([string]$Path)

    # .NET doesn't know the current location of PowerShell
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    return [System.IO.File]::ReadAllText($fullPath)
}

function Write-TextFile {
    param(
        [string]$Path,
        [string]$Content
    )

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    [System.IO.File]::WriteAllText($fullPath, $Content, (New-Object System.Text.UTF8Encoding $false))
}

function Write-ColorOutput {
    param([string]$Color, [string]$Message)
    Write-Host "${Color}${Message}${NC}"
}

function Get-UserInput {
    param(
        [string]$Prompt,
        [string]$DefaultValue = "",
        [bool]$Required = $true
    )
    
    if (-not $Required) {
        $input = Read-Host "$Prompt (optional)"
        return $input
    } elseif ($DefaultValue) {
        $input = Read-Host "$Prompt [$DefaultValue]"
        if ([string]::IsNullOrWhiteSpace($input)) { return $DefaultValue }
        return $input
    } else {
        do {
            $input = Read-Host $Prompt
        } while ([string]::IsNullOrWhiteSpace($input))
        return $input
    }
}

# Asks a yes/no question, empty input means yes
function Get-Confirmation {
    param([string]$Prompt)

    do {
        $selection = Read-Host "$Prompt (Y/n)"
    } while (-not [string]::IsNullOrWhiteSpace($selection) -and $selection -notmatch '^[YyNn]$')

    return ($selection -notmatch '^[Nn]$')
}

function Get-PCBTemplates {
    param([string]$HardwarePath)
    
    $templates = @()
    $templateFiles = Get-ChildItem -Path $HardwarePath -Filter "Template - *.kicad_pcb" -ErrorAction SilentlyContinue | Sort-Object -Property Name
    
    foreach ($file in $templateFiles) {
        if ($file.Name -match '^Template - ([^_]+)_([^_]+)_(\d+)-layer\.kicad_pcb$') {
            $templates += @{
                DisplayName = "$($matches[1]) - $($matches[2]) - $($matches[3]) layers"
                FileName = $file.Name
                Manufacturer = $matches[1]
                Thickness = $matches[2]
                Layers = $matches[3]
            }
        }
    }
    
    return $templates
}

function Show-PCBTemplateMenu {
    param([array]$Templates)
    
    Write-ColorOutput $BLUE "`n=== Select PCB Template ==="
    for ($i = 0; $i -lt $Templates.Count; $i++) {
        Write-Host "$($i + 1). $($Templates[$i].DisplayName)"
    }
    
    do {
        $selection = Read-Host "`nEnter selection (1-$($Templates.Count))"
        $index = [int]$selection - 1
    } while ($index -lt 0 -or $index -ge $Templates.Count)
    
    return $Templates[$index]
}

function Show-ProjectTypeMenu {
    Write-ColorOutput $BLUE "`n=== Select Project Type ==="
    Write-Host "1. Hardware (KiCad project)"
    Write-Host "2. Hardware with PlatformIO firmware (ESP32, ESP-IDF)"
    Write-Host "3. PlatformIO firmware (ESP32, ESP-IDF)"
    Write-Host "4. ESP-IDF component"

    do {
        $selection = Read-Host "`nEnter selection (1-4) [1]"
        if ([string]::IsNullOrWhiteSpace($selection)) {
            $selection = '1'
        }
    } while ($selection -notmatch '^[1-4]$')

    return [int]$selection
}

# Applies the project type: keeps the selected firmware profile and removes the
# directories and workflows of the other project types
function Set-ProjectType {
    param(
        [bool]$ParamHasHardware,
        [string]$ParamFirmwareProfile,
        [string]$ParamGitRepoLower
    )

    $workflowsDir = ".github\workflows"
    $profilePath = Join-Path "firmware" $ParamFirmwareProfile

    if (-not (Test-Path $profilePath)) {
        Write-ColorOutput $RED "Firmware profile not found: $profilePath"
        exit 1
    }

    # Hardware: KiCad project, hardware workflows and the release skills
    if (-not $ParamHasHardware) {
        foreach ($item in @('hardware', 'cad', '3d-print', '.github\skills', '.claude\skills')) {
            if (Test-Path $item) {
                Remove-Item -Path $item -Recurse -Force
            }
        }
        # .claude only contains the pointers to the skills
        if ((Test-Path ".claude") -and -not (Get-ChildItem -Path ".claude" -Force)) {
            Remove-Item -Path ".claude" -Force
        }
        Get-ChildItem -Path $workflowsDir -Filter "hw-*.yaml" | Remove-Item -Force
        Write-ColorOutput $GREEN "Removed hardware directories, workflows and skills"
    }

    # Workflows of the firmware profiles that are not used
    if ($ParamFirmwareProfile -ne 'platformio') {
        Get-ChildItem -Path $workflowsDir -Filter "fw-platformio.yaml" | Remove-Item -Force
    }
    if ($ParamFirmwareProfile -ne 'esp-idf-component') {
        Get-ChildItem -Path $workflowsDir -Filter "fw-esp-component*.yaml" | Remove-Item -Force
    }

    if ($ParamFirmwareProfile -eq 'esp-idf-component') {
        # The component is the repository root, the profile brings its own
        # README.md, CHANGELOG.md and .gitignore
        foreach ($item in @('README.md', '.gitignore')) {
            if (Test-Path $item) {
                Remove-Item -Path $item -Force
            }
        }
        Get-ChildItem -Path $profilePath -Force | Copy-Item -Destination "." -Recurse -Force
        Remove-Item -Path "firmware" -Recurse -Force

        # Name the sources after the component
        Rename-Item -Path "include\template.h" -NewName "$ParamGitRepoLower.h"
        Rename-Item -Path "src\template.c" -NewName "$ParamGitRepoLower.c"

        $formatWorkflow = Join-Path $workflowsDir "fw-format.yaml"
        if (Test-Path $formatWorkflow) {
            $formatContent = (Read-TextFile $formatWorkflow) -replace '(?m)^  source_dirs: [^\r\n]*', '  source_dirs: src include examples'
            Write-TextFile $formatWorkflow $formatContent
        }
    } else {
        # The selected profile becomes the content of firmware/
        Get-ChildItem -Path "firmware" -Directory -Force | Where-Object { $_.Name -ne $ParamFirmwareProfile } |
            Remove-Item -Recurse -Force
        Get-ChildItem -Path $profilePath -Force | Copy-Item -Destination "firmware" -Recurse -Force
        Remove-Item -Path $profilePath -Recurse -Force
    }

    # README badges of removed workflows
    if (Test-Path "README.md") {
        $readmeLines = (Read-TextFile "README.md") -split '\r?\n'
        foreach ($workflowName in @('hw-pcb.yaml', 'fw-platformio.yaml', 'fw-esp-component.yaml')) {
            if (-not (Test-Path (Join-Path $workflowsDir $workflowName))) {
                $readmeLines = $readmeLines | Where-Object { $_ -notlike "*actions/workflows/$workflowName*" }
            }
        }
        if (-not $ParamHasHardware) {
            $readmeLines = $readmeLines | Where-Object { $_ -notmatch '^- \*\*`(3d-print|cad|\$\{BOARD_NAME_LOWER\})`\*\*' }
        }
        Write-TextFile "README.md" ($readmeLines -join [Environment]::NewLine)
    }

    Write-ColorOutput $GREEN "Applied project type (firmware profile: $ParamFirmwareProfile)"
}

# Configures the website of the project (GitHub Pages, GitLab Pages). The content
# is defined in docs/pages.json, without a website its files are removed
function Set-ProjectWebsite {
    param(
        [bool]$ParamHardware,
        [bool]$ParamSoftware,
        [string]$ParamFirmwareProfile,
        [string]$ParamProjectName,
        [string]$ParamDescription
    )

    if (-not $ParamHardware -and -not $ParamSoftware) {
        foreach ($item in @('docs', 'scripts\python\build-pages.py')) {
            if (Test-Path $item) {
                Remove-Item -Path $item -Recurse -Force
            }
        }
        Get-ChildItem -Path ".github\workflows" -Filter "docs-*.yaml" | Remove-Item -Force
        # README badge with the link to the website and entry of the directory
        if (Test-Path "README.md") {
            $readmeLines = (Read-TextFile "README.md") -split '\r?\n' | Where-Object {
                $_ -notlike '*.github.io/${GIT_REPO}/*' -and $_ -notmatch '^- \*\*`docs`\*\*'
            }
            Write-TextFile "README.md" ($readmeLines -join [Environment]::NewLine)
        }
        Write-ColorOutput $GREEN "Removed the project website"
        return
    }

    # The ESP-IDF component documents itself in the README.md
    $documents = ''
    if ($ParamSoftware) {
        if ($ParamFirmwareProfile -eq 'esp-idf-component') {
            $documents = "`n        `"README.md`"`n    "
        } else {
            $documents = "`n        `"firmware/docs/index.adoc`",`n        `"firmware/docs/*.adoc`"`n    "
        }
    }

    $lines = @(
        '{'
        '    "name": "' + $ParamProjectName.Replace('\', '\\').Replace('"', '\"') + '",'
        '    "description": "' + $ParamDescription.Replace('\', '\\').Replace('"', '\"') + '",'
        '    "hardware": ' + $ParamHardware.ToString().ToLower() + ','
        '    "documents": [' + $documents + ']'
        '}'
    )

    New-Item -ItemType Directory -Force -Path "docs" | Out-Null
    # UTF-8 without BOM, Python can not read a JSON file with a BOM
    $pagesFile = Join-Path (Get-Location).ProviderPath "docs\pages.json"
    Write-TextFile $pagesFile (($lines -join "`n") + "`n")
    Write-ColorOutput $GREEN "Configured the project website: docs/pages.json"
}

function Show-LicenseMenu {
    Write-ColorOutput $BLUE "`n=== Select Open Source License ==="
    Write-Host "1. MIT"
    Write-Host "2. Apache 2.0"
    Write-Host "3. GPL 3.0"
    Write-Host "4. LGPL 3.0"
    Write-Host "5. BSD 2-Clause"
    Write-Host "6. BSD 3-Clause"
    Write-Host "7. MPL 2.0"
    Write-Host "8. AGPL 3.0"
    Write-Host "9. Unlicense"
    Write-Host "10. CC0 1.0"
    Write-Host "11. None"
    
    do {
        $selection = Read-Host "`nEnter selection (1-11)"
    } while ($selection -notmatch '^([1-9]|1[01])$')
    
    return [int]$selection
}

function Update-KiCadTextVariables {
    param(
        [string]$KicadProFile,
        [string]$ParamProjectName,
        [string]$ParamBoardName,
        [string]$ParamDesigner,
        [string]$ParamCompany,
        [string]$ParamDate,
        [string]$ParamRevision,
        [string]$ParamGitUrl
    )
    
    if (-not (Test-Path $KicadProFile)) {
        Write-ColorOutput $YELLOW "Warning: KiCad project file not found: $KicadProFile"
        return
    }
    
    # Read the JSON file
    $jsonContent = Read-TextFile $KicadProFile | ConvertFrom-Json
    
    # Update text_variables
    if ($null -eq $jsonContent.text_variables) {
        $jsonContent | Add-Member -MemberType NoteProperty -Name "text_variables" -Value @{}
    }
    
    $jsonContent.text_variables.PROJECT_NAME = $ParamProjectName
    $jsonContent.text_variables.BOARD_NAME = $ParamBoardName
    $jsonContent.text_variables.DESIGNER = $ParamDesigner
    $jsonContent.text_variables.COMPANY = if ([string]::IsNullOrWhiteSpace($ParamCompany)) { "" } else { $ParamCompany }
    $jsonContent.text_variables.RELEASE_DATE = $ParamDate
    $jsonContent.text_variables.RELEASE_DATE_NUM = (Get-Date -Format "yyyy-MM-dd")
    $jsonContent.text_variables.REVISION = $ParamRevision
    $jsonContent.text_variables.GIT_URL = $ParamGitUrl

    # Replace the references to the template project name
    if ($null -ne $jsonContent.meta -and $null -ne $jsonContent.meta.filename) {
        $jsonContent.meta.filename = "$ParamBoardName.kicad_pro"
    }
    if ($null -ne $jsonContent.schematic -and $null -ne $jsonContent.schematic.top_level_sheets) {
        foreach ($sheet in $jsonContent.schematic.top_level_sheets) {
            if ($sheet.filename -eq 'Template.kicad_sch') { $sheet.filename = "$ParamBoardName.kicad_sch" }
            if ($sheet.name -eq 'Template') { $sheet.name = $ParamBoardName }
        }
    }
    if ($null -ne $jsonContent.sheets) {
        foreach ($sheet in $jsonContent.sheets) {
            if ($sheet.Count -gt 1 -and $sheet[1] -eq 'Template') { $sheet[1] = $ParamBoardName }
        }
    }
    
    # Write back to file with proper formatting
    Write-TextFile $KicadProFile (($jsonContent | ConvertTo-Json -Depth 100) + [Environment]::NewLine)
    
    Write-ColorOutput $GREEN "Updated text_variables in: $KicadProFile"
}

function Get-LicenseInfo {
    param([int]$Selection)
    
    $licenses = @{
        1 = @{ Name = "MIT"; Badge = "MIT-yellow"; Key = "mit" }
        2 = @{ Name = "Apache 2.0"; Badge = "Apache%202.0-blue"; Key = "apache-2-0" }
        3 = @{ Name = "GPL 3.0"; Badge = "GPL%203.0-blue"; Key = "gpl-3-0" }
        4 = @{ Name = "LGPL 3.0"; Badge = "LGPL%203.0-blue"; Key = "lgpl-3-0" }
        5 = @{ Name = "BSD 2-Clause"; Badge = "BSD%202--Clause-orange"; Key = "bsd-2-clause" }
        6 = @{ Name = "BSD 3-Clause"; Badge = "BSD%203--Clause-orange"; Key = "bsd-3-clause" }
        7 = @{ Name = "MPL 2.0"; Badge = "MPL%202.0-brightgreen"; Key = "mpl-2-0" }
        8 = @{ Name = "AGPL 3.0"; Badge = "AGPL%203.0-blue"; Key = "agpl-3-0" }
        9 = @{ Name = "Unlicense"; Badge = "Unlicense-blue"; Key = "unlicense" }
        10 = @{ Name = "CC0 1.0"; Badge = "CC0%201.0-lightgrey"; Key = "cc0-1-0" }
        11 = @{ Name = "None"; Badge = ""; Key = "" }
    }
    
    return $licenses[$Selection]
}

function Download-License {
    param(
        [string]$LicenseKey,
        [string]$Destination,
        [string]$Year,
        [string]$Author
    )
    
    if ([string]::IsNullOrWhiteSpace($LicenseKey)) {
        Write-ColorOutput $YELLOW "No license selected, skipping license file creation"
        return
    }
    
    # The key is the name of the license at opensource.org (gpl-3-0), the file is
    # named after the SPDX identifier (gpl-3.0)
    $licenseId = $LicenseKey -replace '-0$', '.0'
    $url = "https://raw.githubusercontent.com/github/choosealicense.com/gh-pages/_licenses/$licenseId.txt"
    
    try {
        $content = Invoke-WebRequest -Uri $url -UseBasicParsing | Select-Object -ExpandProperty Content
        # Remove the description of the license (YAML front matter) before the text
        $content = $content -replace '\A---\r?\n[\s\S]*?\n---\r?\n(?:[ \t]*\r?\n)*', ''
        $content = $content.Replace('[year]', $Year).Replace('[fullname]', $Author)
        Write-TextFile $Destination $content
        Write-ColorOutput $GREEN "License file created: $Destination"
    } catch {
        Write-ColorOutput $YELLOW "Failed to download license template from $url"
        Write-ColorOutput $YELLOW "Creating placeholder license file"
        Write-TextFile $Destination ("LICENSE PLACEHOLDER - Please replace with actual license text" + [Environment]::NewLine)
        Write-ColorOutput $GREEN "Placeholder license file created: $Destination"
    }
}

function Replace-AllVariables {
    param(
        [string]$ParamProjectPath,
        [string]$ParamProjectName,
        [string]$ParamBoardName,
        [string]$ParamDesigner,
        [string]$ParamCompany,
        [string]$ParamRevision,
        [string]$ParamGitUrl,
        [string]$ParamMasterBranch,
        [string]$ParamEmail,
        [string]$ParamGitUser,
        [string]$ParamGitRepo
    )
    
    # Files to skip (already handled or binary)
    $skipExtensions = @('.kicad_pcb', '.kicad_sch', '.kicad_pro', '.kicad_prl', '.kicad_wks', '.png', '.jpg', '.jpeg', '.gif', '.pdf', '.zip', '.tar.gz', '.o', '.so', '.dll', '.exe')
    $skipDirs = @('__pycache__', '.git', '.svn', 'node_modules')
    
    # Get current dates
    $releaseDate = Get-Date -Format "dd-MMM-yyyy"
    $releaseDateNum = Get-Date -Format "yyyy-MM-dd"
    
    # Company value (empty string if not provided)
    $companyValue = if ([string]::IsNullOrWhiteSpace($ParamCompany)) { "" } else { $ParamCompany }
    
    # Create lowercase anchor for Markdown ToC
    $projectNameAnchor = $ParamProjectName.ToLower() -replace ' ', '-' -replace '[^a-z0-9-]', ''
    $boardNameAnchor = $ParamBoardName.ToLower() -replace ' ', '-' -replace '[^a-z0-9-]', ''
    $boardNameLower = $ParamBoardName.ToLower()

    # Repository name as C identifier (file names, functions, CMake variables)
    $gitRepoLower = $ParamGitRepo.ToLower() -replace '-', '_'
    $gitRepoUpper = $ParamGitRepo.ToUpper() -replace '-', '_'
    
    Write-ColorOutput $BLUE "Replacing variables in all template files..."
    
    # Find all text files recursively
    Get-ChildItem -Path $ParamProjectPath -Recurse -File | Where-Object {
        # Skip directories
        $skip = $false
        foreach ($dir in $skipDirs) {
            if ($_.FullName -like "*\$dir\*") {
                $skip = $true
                break
            }
        }
        
        if ($skip) { return $false }
        
        # Skip based on extension
        foreach ($ext in $skipExtensions) {
            if ($_.Extension -eq $ext) {
                return $false
            }
        }
        
        # Skip backup files
        if ($_.Name -match '~$|\.bak$') {
            return $false
        }
        
        return $true
    } | ForEach-Object {
        try {
            # Try to read as text file
            $content = Read-TextFile $_.FullName
            
            # Replace all variables
            $modified = $false
            $replacements = @{
                '${PROJECT_NAME}' = $ParamProjectName
                '${BOARD_NAME}' = $ParamBoardName
                '${DESIGNER}' = $ParamDesigner
                '${COMPANY}' = $companyValue
                '${REVISION}' = $ParamRevision
                '${RELEASE_DATE}' = $releaseDate
                '${RELEASE_DATE_NUM}' = $releaseDateNum
                '${PROJECT_NAME_ANCHOR}' = $projectNameAnchor
                '${BOARD_NAME_ANCHOR}' = $boardNameAnchor
                '${BOARD_NAME_LOWER}' = $boardNameLower
                '${MASTER_BRANCH}' = $ParamMasterBranch
                '${EMAIL}' = $ParamEmail
                '${GIT_USER}' = $ParamGitUser
                '${GIT_REPO}' = $ParamGitRepo
                '${GIT_REPO_LOWER}' = $gitRepoLower
                '${GIT_REPO_UPPER}' = $gitRepoUpper
                '${GIT_URL}' = ($ParamGitUrl -replace '\.git$', '')
                '"$Project"' = $ParamProjectName
                '"$Designer"' = $ParamDesigner
                '"$Email"' = $ParamEmail
                '"$User"' = $ParamGitUser
            }
            
            foreach ($key in $replacements.Keys) {
                if ($content -match [regex]::Escape($key)) {
                    $content = $content -replace [regex]::Escape($key), $replacements[$key]
                    $modified = $true
                }
            }
            
            # Write back if modified
            if ($modified) {
                Write-TextFile $_.FullName $content
            }
        } catch {
            # Skip binary files or files we can't read
        }
    }
    
    Write-ColorOutput $GREEN "Completed variable replacement in template files"
}

# Main Script
Write-ColorOutput $BLUE "========================================"
Write-ColorOutput $BLUE "  KiCad Project Initialization Script  "
Write-ColorOutput $BLUE "========================================"

# Step 1: Get project information
$PROJECT_NAME = Get-UserInput "Enter project name"
$BOARD_NAME = Get-UserInput "Enter KiCad board name" -DefaultValue $PROJECT_NAME
$DESIGNER = Get-UserInput "Enter designer name"
$EMAIL = Get-UserInput "Enter designer email"
$GIT_URL = Get-UserInput "Enter GitHub repository URL (e.g., https://github.com/user/repo)"

# Parse GitHub user and repo from URL
if ($GIT_URL -match 'github\.com[:/]([^/]+)/([^/\.]+)') {
    $GIT_USER = $matches[1]
    $GIT_REPO = $matches[2]
} else {
    Write-ColorOutput $RED "Invalid GitHub URL format"
    exit 1
}

# Use the plain repository URL everywhere (links are built from it)
$GIT_URL = $GIT_URL.TrimEnd('/') -replace '\.git$', ''

$COMPANY = Get-UserInput "Enter company name" -Required $false

$MASTER_BRANCH = Get-UserInput "Enter main branch name" -DefaultValue "main"
$TARGET_DIR = Get-UserInput "Enter target directory for project" -DefaultValue (Get-Location).Path

$PROJECT_TYPE = Show-ProjectTypeMenu
switch ($PROJECT_TYPE) {
    1 { $PROJECT_TYPE_NAME = "Hardware"; $HAS_HARDWARE = $true; $FIRMWARE_PROFILE = "blank" }
    2 { $PROJECT_TYPE_NAME = "Hardware with PlatformIO firmware"; $HAS_HARDWARE = $true; $FIRMWARE_PROFILE = "platformio" }
    3 { $PROJECT_TYPE_NAME = "PlatformIO firmware"; $HAS_HARDWARE = $false; $FIRMWARE_PROFILE = "platformio" }
    4 { $PROJECT_TYPE_NAME = "ESP-IDF component"; $HAS_HARDWARE = $false; $FIRMWARE_PROFILE = "esp-idf-component" }
}
Write-ColorOutput $GREEN "Selected project type: $PROJECT_TYPE_NAME"

# Step 2: Determine KiCad library path
# Script is in Scripts/ folder, template is one level up
$SCRIPT_DIR = Split-Path -Parent $PSCommandPath
if ([string]::IsNullOrEmpty($KicadLibraryPath)) {
    $KicadLibraryPath = Split-Path -Parent $SCRIPT_DIR
}

$TEMPLATE_PATH = Join-Path $KicadLibraryPath "Template-Project"

if (-not (Test-Path $TEMPLATE_PATH)) {
    Write-ColorOutput $RED "Template directory not found: $TEMPLATE_PATH"
    Write-ColorOutput $YELLOW "Expected path: $TEMPLATE_PATH"
    Write-ColorOutput $YELLOW "Make sure Template-Project exists in the KiCad root directory"
    exit 1
}

Write-ColorOutput $GREEN "Using template from: $TEMPLATE_PATH"

if ($HAS_HARDWARE) {
    # Step 2b: Select PCB template
    Write-ColorOutput $BLUE "`nScanning for PCB templates..."
    $PCB_TEMPLATES = Get-PCBTemplates -HardwarePath (Join-Path $TEMPLATE_PATH "hardware")

    if ($PCB_TEMPLATES.Count -eq 0) {
        Write-ColorOutput $RED "No PCB templates found in template directory"
        exit 1
    }

    $SELECTED_PCB = Show-PCBTemplateMenu -Templates $PCB_TEMPLATES
    $PCB_FILENAME = $SELECTED_PCB.FileName
    $PCB_MANUFACTURER = $SELECTED_PCB.Manufacturer
    $PCB_THICKNESS = $SELECTED_PCB.Thickness
    $PCB_LAYERS = $SELECTED_PCB.Layers

    Write-ColorOutput $GREEN "Selected PCB template: $PCB_MANUFACTURER - $PCB_THICKNESS - $PCB_LAYERS layers"
}

# Step 2c: Select the content of the project website
$WEBSITE_HARDWARE = $false
if ($HAS_HARDWARE) {
    $WEBSITE_HARDWARE = Get-Confirmation "Publish the hardware documentation on the project website?"
}
$WEBSITE_SOFTWARE = Get-Confirmation "Publish the software documentation on the project website?"
$PROJECT_DESCRIPTION = ""
if ($WEBSITE_HARDWARE -or $WEBSITE_SOFTWARE) {
    $PROJECT_DESCRIPTION = Get-UserInput "Enter project description for the website" -Required $false
}

# Create lowercase versions for directory names
$PROJECT_NAME_ANCHOR = $PROJECT_NAME.ToLower() -replace ' ', '-' -replace '[^a-z0-9-]', ''
$BOARD_NAME_ANCHOR = $BOARD_NAME.ToLower() -replace ' ', '-' -replace '[^a-z0-9-]', ''
$BOARD_NAME_LOWER = $BOARD_NAME.ToLower()
$GIT_REPO_LOWER = $GIT_REPO.ToLower() -replace '-', '_'

# Step 3: Create project directory
Write-ColorOutput $BLUE "`nCreating project directory: $PROJECT_NAME"
$PROJECT_PATH = Join-Path $TARGET_DIR $PROJECT_NAME

if (-not (Test-Path $TARGET_DIR)) {
    New-Item -ItemType Directory -Path $TARGET_DIR -Force | Out-Null
}

if (Test-Path $PROJECT_PATH) {
    Write-ColorOutput $RED "Directory '$PROJECT_PATH' already exists!"
    exit 1
}

Copy-Item -Path $TEMPLATE_PATH -Destination $PROJECT_PATH -Recurse
Set-Location $PROJECT_PATH

# Remove .git directory from copied template to avoid conflicts
if (Test-Path ".git") {
    Remove-Item -Path ".git" -Recurse -Force
    Write-ColorOutput $GREEN "Removed .git directory from template"
}

# Remove local KiCad files (backups, footprint cache, local settings, lock files)
# copied from the template
Get-ChildItem -Path "hardware" -Force | Where-Object {
    $_.Name -like '*-backups' -or $_.Name -eq 'fp-info-cache' -or $_.Name -like '*.kicad_prl' -or $_.Name -like '*.lck'
} | Remove-Item -Recurse -Force
Write-ColorOutput $GREEN "Removed local KiCad files from template"

# Step 3a: Apply the project type
Write-ColorOutput $BLUE "Applying project type: $PROJECT_TYPE_NAME"
Set-ProjectType -ParamHasHardware $HAS_HARDWARE -ParamFirmwareProfile $FIRMWARE_PROFILE -ParamGitRepoLower $GIT_REPO_LOWER

# Configure the project website
Set-ProjectWebsite -ParamHardware $WEBSITE_HARDWARE -ParamSoftware $WEBSITE_SOFTWARE -ParamFirmwareProfile $FIRMWARE_PROFILE -ParamProjectName $PROJECT_NAME -ParamDescription $PROJECT_DESCRIPTION

if ($HAS_HARDWARE) {
    # Step 3b: Replace PCB template with selected one
    Write-ColorOutput $BLUE "Applying PCB template: $PCB_FILENAME"
    $SOURCE_PCB = $PCB_FILENAME
    $TARGET_PCB = "Template.kicad_pcb"

    Set-Location hardware

    if (Test-Path $SOURCE_PCB) {
        Copy-Item -Path $SOURCE_PCB -Destination $TARGET_PCB -Force
        Write-ColorOutput $GREEN "Applied PCB template: $PCB_MANUFACTURER - $PCB_THICKNESS - $PCB_LAYERS layers"
    } else {
        Write-ColorOutput $RED "Error: Selected template file not found: $SOURCE_PCB"
        exit 1
    }

    # Remove all Template - *.kicad_pcb files and their associated project files
    Get-ChildItem -Filter "Template - *" | Where-Object { $_.Extension -in @('.kicad_pcb', '.kicad_pro', '.kicad_prl') } | Remove-Item
    Write-ColorOutput $GREEN "Cleaned up unused PCB template files"

    # Set the board thickness of the selected template in the fabrication notes
    if (($PCB_THICKNESS -match '^(\d+(\.\d+)?)mm$') -and (Test-Path "Template.kicad_pro")) {
        $culture = [System.Globalization.CultureInfo]::InvariantCulture
        $boardThickness = [double]::Parse($matches[1], $culture).ToString("0.000", $culture)
        $projectContent = Read-TextFile "Template.kicad_pro"
        $projectContent = $projectContent -replace '(BOARD THICKNESS(\\t)+)[0-9.]+ mm', "`${1}$boardThickness mm"
        Write-TextFile "Template.kicad_pro" $projectContent
        Write-ColorOutput $GREEN "Updated the board thickness in the fabrication notes"
    }

    # Replace "Template" with BOARD_NAME in the PCB file
    Write-ColorOutput $BLUE "Updating board name in PCB file"
    if (Test-Path $TARGET_PCB) {
        $pcbContent = Read-TextFile $TARGET_PCB
        $pcbContent = $pcbContent -replace 'BOARD_NAME" "Template"', "BOARD_NAME`" `"$BOARD_NAME`""
        $pcbContent = $pcbContent -replace 'PROJECT_NAME" "Template"', "PROJECT_NAME`" `"$PROJECT_NAME`""
        Write-TextFile $TARGET_PCB $pcbContent
        Write-ColorOutput $GREEN "Updated BOARD_NAME and PROJECT_NAME in PCB file"
    }

    Set-Location ..
}

# Remove VARIABLES.md from the project root
if (Test-Path "VARIABLES.md") {
    Remove-Item "VARIABLES.md" -Force
    Write-ColorOutput $GREEN "Removed VARIABLES.md from project"
}

if ($HAS_HARDWARE) {
    # Step 4: Rename hardware directory
    Write-ColorOutput $BLUE "Renaming 'hardware' directory to '$BOARD_NAME_LOWER'"
    if (Test-Path "hardware") {
        Rename-Item -Path "hardware" -NewName $BOARD_NAME_LOWER
    }

    # Step 5: Rename KiCad project files
    Write-ColorOutput $BLUE "Renaming KiCad project files from 'Template' to '$BOARD_NAME'"
    if (Test-Path $BOARD_NAME_LOWER) {
        Set-Location $BOARD_NAME_LOWER
        Get-ChildItem -Filter "Template.*" | ForEach-Object {
            $newName = $_.Name -replace "^Template", $BOARD_NAME
            Rename-Item -Path $_.Name -NewName $newName
            Write-ColorOutput $GREEN "  Renamed: $($_.Name) -> $newName"
        }
    
        # Update Sheet Title in main schematic file
        $MAIN_SCH = "$BOARD_NAME.kicad_sch"
        if (Test-Path $MAIN_SCH) {
            $schContent = (Read-TextFile $MAIN_SCH) -replace '\(title "Template"\)', "(title `"$BOARD_NAME`")"
            Write-TextFile $MAIN_SCH $schContent
            Write-ColorOutput $GREEN "  Updated Sheet Title in: $MAIN_SCH"
        }

        # Sheet instances (page numbers) are stored per project name
        Get-ChildItem -Filter "*.kicad_sch" | ForEach-Object {
            $text = Read-TextFile $_.FullName
            $updated = $text.Replace('(project "Template"', "(project `"$BOARD_NAME`"")
            if ($updated -ne $text) { Write-TextFile $_.FullName $updated }
        }
        Write-ColorOutput $GREEN "  Updated project name in the schematic sheets"
    
        Set-Location ..
    }

    # Step 5b: Update KiCad text variables
    Write-ColorOutput $BLUE "Updating KiCad project text variables"
    $KICAD_PRO_FILE = Join-Path $BOARD_NAME_LOWER "$BOARD_NAME.kicad_pro"
    $CURRENT_DATE = Get-Date -Format "dd-MMM-yyyy"
    $COMPANY_VALUE = if ([string]::IsNullOrWhiteSpace($COMPANY)) { "" } else { $COMPANY }
    Update-KiCadTextVariables -KicadProFile $KICAD_PRO_FILE -ParamProjectName $PROJECT_NAME -ParamBoardName $BOARD_NAME -ParamDesigner $DESIGNER -ParamCompany $COMPANY_VALUE -ParamDate $CURRENT_DATE -ParamRevision "1.0.0" -ParamGitUrl $GIT_URL

    # Step 5c: Update kibot_main.yaml
    Write-ColorOutput $BLUE "Updating kibot_main.yaml"
    $KIBOT_MAIN = Join-Path $BOARD_NAME_LOWER "kibot_yaml\kibot_main.yaml"
    if (Test-Path $KIBOT_MAIN) {
        $COMPANY_VALUE_KIBOT = if ([string]::IsNullOrWhiteSpace($COMPANY)) { "" } else { $COMPANY }
        $kibotContent = (Read-TextFile $KIBOT_MAIN) `
            -replace "PROJECT_NAME: Project", "PROJECT_NAME: $PROJECT_NAME" `
            -replace "BOARD_NAME: Board", "BOARD_NAME: $BOARD_NAME" `
            -replace "COMPANY: Kampis-Elektroecke", "COMPANY: $COMPANY_VALUE_KIBOT" `
            -replace "DESIGNER: Daniel Kampert", "DESIGNER: $DESIGNER" `
            -replace "GIT_URL: 'https://github.com/Kampi/KiCad'", "GIT_URL: '$GIT_URL'"
        Write-TextFile $KIBOT_MAIN $kibotContent
        Write-ColorOutput $GREEN "Updated: $KIBOT_MAIN"
    }
}

# Step 6: Update .github/workflows files
Write-ColorOutput $BLUE "Updating .github/workflows files"
$WORKFLOWS_DIR = ".github\workflows"
if (Test-Path $WORKFLOWS_DIR) {
    Get-ChildItem -Path $WORKFLOWS_DIR -Filter "*.yaml" | ForEach-Object {
        $workflowFile = $_.FullName
        $workflowContent = Read-TextFile $workflowFile
        
        # Update all occurrences of master_branch
        $workflowContent = $workflowContent -replace 'master_branch: main', "master_branch: $MASTER_BRANCH"
        $workflowContent = $workflowContent -replace 'master_branch: master', "master_branch: $MASTER_BRANCH"
        
        # Update PCB-specific settings
        if ($_.Name -eq 'hw-pcb.yaml') {
            $workflowContent = $workflowContent -replace 'kicad_board: Template-Project', "kicad_board: $BOARD_NAME"
            $workflowContent = $workflowContent -replace 'kibot_variant: PRELIMINARY', 'kibot_variant: DRAFT'
        }
        
        # Update component_release settings
        if ($_.Name -eq 'component_release.yaml') {
            $workflowContent = $workflowContent -replace '\$PROJECT_NAME', $PROJECT_NAME
            $workflowContent = $workflowContent -replace '\$NAMESPACE', $GIT_USER
        }
        
        Write-TextFile $workflowFile $workflowContent
        Write-ColorOutput $GREEN "Updated: $($_.Name)"
    }
}

# Step 7: Select and add license
$LICENSE_SELECTION = Show-LicenseMenu
$LICENSE_INFO = Get-LicenseInfo -Selection $LICENSE_SELECTION
$LICENSE_NAME = $LICENSE_INFO.Name
$LICENSE_BADGE = $LICENSE_INFO.Badge
$LICENSE_KEY = $LICENSE_INFO.Key
$CURRENT_YEAR = (Get-Date).Year

if ($LICENSE_NAME -ne "None") {
    Write-ColorOutput $BLUE "`nAdding license files"
    
    Download-License -LicenseKey $LICENSE_KEY -Destination "LICENSE" -Year $CURRENT_YEAR -Author $DESIGNER
    
    foreach ($dir in @("docs", "cad", $BOARD_NAME_LOWER, "3d-print", "firmware")) {
        if (Test-Path $dir) {
            Download-License -LicenseKey $LICENSE_KEY -Destination "$dir\LICENSE" -Year $CURRENT_YEAR -Author $DESIGNER
        }
    }
}

# Step 8: Update .github/.commit-msg-template
Write-ColorOutput $BLUE "Updating .github/.commit-msg-template"
$COMMIT_TEMPLATE = ".github\.commit-msg-template"
if (Test-Path $COMMIT_TEMPLATE) {
    $commitContent = (Read-TextFile $COMMIT_TEMPLATE) -replace 'Signed-off-by:[^\r\n]*', "Signed-off-by: $DESIGNER <$EMAIL>"
    Write-TextFile $COMMIT_TEMPLATE $commitContent
    Write-ColorOutput $GREEN "Updated: $COMMIT_TEMPLATE"
}

# Step 9: Update README.md
Write-ColorOutput $BLUE "Updating README.md"
if (Test-Path "README.md") {
    $content = Read-TextFile "README.md"
    $content = $content -replace '"\$Project"', $PROJECT_NAME
    $content = $content -replace '"\$User"', $GIT_USER
    $content = $content -replace '"\$Designer"', $DESIGNER
    $content = $content -replace '"\$Email"', $EMAIL
    
    $displayBadge = if (-not [string]::IsNullOrWhiteSpace($LICENSE_BADGE)) { $LICENSE_BADGE } else { "No-License-lightgrey" }
    $displayLink = if (-not [string]::IsNullOrWhiteSpace($LICENSE_BADGE)) { "https://opensource.org/license/$LICENSE_KEY/" } else { "https://choosealicense.com/no-permission/" }
    $content = $content -replace [regex]::Escape('${LICENSE_BADGE}'), $displayBadge
    $content = $content -replace [regex]::Escape('${LICENSE_LINK}'), $displayLink
    
    # Remove .git extension if present
    $GIT_URL_CLEAN = $GIT_URL -replace '\.git$', ''
    $content = $content -replace '\$\{GIT_URL\}', $GIT_URL_CLEAN
    $content = $content -replace 'https://github\.com/"\$User"/"\$Project"', $GIT_URL_CLEAN
    
    $PROJECT_LOWER = $PROJECT_NAME.ToLower() -replace ' ', '-' -replace '[^a-z0-9-]', ''
    $content = $content -replace '#"\$project"', "#$PROJECT_LOWER"
    
    Write-TextFile "README.md" $content
    Write-ColorOutput $GREEN "Updated: README.md"
}

# Step 9b: Replace all variables in template files
Replace-AllVariables -ParamProjectPath (Get-Location).Path -ParamProjectName $PROJECT_NAME -ParamBoardName $BOARD_NAME -ParamDesigner $DESIGNER -ParamCompany $COMPANY -ParamRevision "1.0.0" -ParamGitUrl $GIT_URL -ParamMasterBranch $MASTER_BRANCH -ParamEmail $EMAIL -ParamGitUser $GIT_USER -ParamGitRepo $GIT_REPO

# Step 9c: Create basic AsciiDoc documentation
Write-ColorOutput $BLUE "Creating AsciiDoc documentation"
$DOCS_DIR = "firmware\docs"
# The ESP-IDF component documents itself in the README.md
if ($FIRMWARE_PROFILE -ne 'esp-idf-component') {
    New-Item -ItemType Directory -Force -Path $DOCS_DIR | Out-Null
}
if (Test-Path $DOCS_DIR) {
    $asciidocContent = @"
= $PROJECT_NAME Documentation
$DESIGNER <$EMAIL>
v1.0, $(Get-Date -Format 'yyyy-MM-dd')
:toc: left
:toclevels: 3
:icons: font
:source-highlighter: highlight.js

== Overview

This document provides comprehensive documentation for the *$PROJECT_NAME* hardware project.

== Project Information

[cols="1,2"]
|===
|Project Name |$PROJECT_NAME
|Board Name |$BOARD_NAME
|Designer |$DESIGNER
|Email |$EMAIL
|Company |$(if ($COMPANY) { $COMPANY } else { 'N/A' })
|Repository |$GIT_URL
|License |$(if ($LICENSE_NAME) { $LICENSE_NAME } else { 'TBD' })
|===

== Getting Started

=== Prerequisites

* KiCad 7.0 or later
* Basic understanding of PCB design

=== Project Structure

Refer to the main README.md for detailed information about the project structure.

== Hardware Design

=== Schematic

TBD - Add schematic overview and block diagrams

=== PCB Layout

TBD - Add PCB layout information and design considerations

=== Bill of Materials (BoM)

TBD - Add component list and sourcing information

== Assembly Instructions

TBD - Add assembly steps and guidelines

== Testing & Validation

TBD - Add testing procedures and validation criteria

== Revision History

[cols="1,2,2,3"]
|===
|Version |Date |Author |Changes

|1.0
|$(Get-Date -Format 'yyyy-MM-dd')
|$DESIGNER
|Initial release

|===
"@
    Write-TextFile "$DOCS_DIR\index.adoc" ($asciidocContent + [Environment]::NewLine)
    Write-ColorOutput $GREEN "Created: $DOCS_DIR\index.adoc"
}

# Step 10: Initialize Git repository
Write-ColorOutput $BLUE "`nInitializing Git repository"
$gitInitResult = git init 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-ColorOutput $RED "Failed to initialize Git repository: $gitInitResult"
    Write-ColorOutput $YELLOW "Continuing without Git initialization..."
} else {
    $CURRENT_PATH = (Get-Location).Path
    git config --global --add safe.directory $CURRENT_PATH 2>&1 | Out-Null

    git config user.name $DESIGNER 2>&1 | Out-Null
    git config user.email $EMAIL 2>&1 | Out-Null

    git config commit.template ".github/.commit-msg-template" 2>&1 | Out-Null
    Write-ColorOutput $GREEN "Set commit message template to .github/.commit-msg-template"

    git branch -M $MASTER_BRANCH 2>&1 | Out-Null
    Write-ColorOutput $GREEN "Set default branch to '$MASTER_BRANCH'"

    # Step 11: Add remote
    $existingRemotes = git remote 2>&1
    if ($existingRemotes -contains "origin") {
        git remote set-url origin $GIT_URL 2>&1 | Out-Null
        Write-ColorOutput $GREEN "Updated remote: $GIT_URL"
    } else {
        git remote add origin $GIT_URL 2>&1 | Out-Null
        Write-ColorOutput $GREEN "Added remote: $GIT_URL"
    }

    # Step 12: Initial commit
    Write-ColorOutput $BLUE "Creating initial commit"
    git add . 2>&1 | Out-Null

    $commitMessage = @"
chore: Initialize project $PROJECT_NAME

Initial project setup with KiCad template structure

Signed-off-by: $DESIGNER <$EMAIL>
"@

    git commit -m $commitMessage 2>&1 | Out-Null
    Write-ColorOutput $GREEN "Initial commit created"

    # Step 13: Push to GitHub
    Write-ColorOutput $BLUE "Pushing to GitHub"
    $pushConfirm = Read-Host "Push to GitHub now? (y/N)"
    if ($pushConfirm -match '^[Yy]$') {
        git push -u origin $MASTER_BRANCH 2>&1 | Out-Null
        Write-ColorOutput $GREEN "Pushed to GitHub successfully"
    } else {
        Write-ColorOutput $YELLOW "Skipped push to GitHub. You can push later with: git push -u origin $MASTER_BRANCH"
    }
}

# Summary
Write-ColorOutput $GREEN "`n========================================"
Write-ColorOutput $GREEN "  Project Initialization Complete!     "
Write-ColorOutput $GREEN "========================================"
Write-ColorOutput $BLUE "`nProject Details:"
Write-ColorOutput $BLUE "  Project Name: $PROJECT_NAME"
Write-ColorOutput $BLUE "  Project Type: $PROJECT_TYPE_NAME"
Write-ColorOutput $BLUE "  Board Name: $BOARD_NAME"
Write-ColorOutput $BLUE "  Designer: $DESIGNER <$EMAIL>"
Write-ColorOutput $BLUE "  Git URL: $GIT_URL"
Write-ColorOutput $BLUE "  License: $LICENSE_NAME"
Write-ColorOutput $BLUE "`nNext steps:"
Write-ColorOutput $BLUE "  1. cd $PROJECT_NAME"
Write-ColorOutput $BLUE "  2. Review and customize the project files"
Write-ColorOutput $BLUE "  3. Start developing!"
