#!/bin/bash
#
# init-project.sh - KiCad Project Initialization Script (Linux/macOS)
#
# Usage:
#   ./Scripts/init-project.sh
#
# Non-interactive usage (pipe all inputs in order):
#   echo -e "<project>\n<board>\n<designer>\n<email>\n<git-url>\n<company>\n<branch>\n<dir>\n<type#>\n<pcb#>\n<web-hw>\n<web-sw>\n<description>\n<license#>" | ./Scripts/init-project.sh
#   Leave out <pcb#> and <web-hw> for the project types without hardware (3 and 4)
#   and <description> if the website is not used.
#
# Description:
#   Interactive script that creates a complete new KiCad project from the
#   Template-Project directory. It performs the following steps:
#
#   1.  Collects project metadata from the user (name, board, designer, etc.)
#       and the project type (hardware, PlatformIO firmware, ESP-IDF component)
#   2.  Scans Template-Project/hardware/ for available PCB templates and lets
#       the user select one (project types with hardware only)
#   3.  Creates the project directory at the chosen target location
#   4.  Copies the full template structure, removes template artefacts and
#       applies the project type (firmware profile, workflows, directories)
#       and the selected content of the project website (docs/pages.json)
#   5.  Applies the selected PCB template and removes unused ones
#   6.  Renames all project files from 'Template.*' to '<BoardName>.*'
#   7.  Updates KiCad project text variables in the .kicad_pro file
#   8.  Updates kibot_main.yaml with project-specific definitions
#   9.  Updates all .github/workflows/*.yaml files (branch, board name, etc.)
#   10. Prompts for a license selection and downloads the license text
#   11. Updates .github/.commit-msg-template with the designer sign-off
#   12. Replaces all \${...} placeholders in every text file of the project
#   13. Creates AsciiDoc documentation scaffolding in firmware/docs/
#   14. Initialises a Git repository with an initial commit
#   15. Optionally pushes the repository to GitHub
#
# Input order (interactive prompts / pipe order):
#   1.  Project name
#   2.  KiCad board name          (default: project name)
#   3.  Designer name
#   4.  Designer email
#   5.  GitHub repository URL     (user and repo extracted automatically)
#   6.  Company name              (optional)
#   7.  Main branch name          (default: main)
#   8.  Target directory          (default: current directory)
#   9.  Project type selection    (1-4, default: 1)
#   10. PCB template selection    (number, project types with hardware only)
#   11. Hardware on the website   (Y/n, project types with hardware only)
#   12. Software on the website   (Y/n)
#   13. Project description       (optional, only if the website is used)
#   14. License selection         (1-11)
#   15. Push to GitHub now        (y/N)
#
# Requirements:
#   - Bash
#   - Python 3 (for JSON processing)
#   - Git
#   - curl (for license download)
#   - KiCad 10.0 or later
#   - KICAD_LIBRARY environment variable set to the KiCad root directory,
#     OR the script must be run from inside the KiCad root directory
#
# Author: GitHub Copilot
# Date: 2026-01-18

set -e  # Exit on error

# ANSI Color Codes
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_color() {
    local color=$1
    local message=$2
    echo -e "${color}${message}${NC}"
}

# Function to get user input
get_input() {
    local prompt=$1
    local default=$2
    local required=${3:-true}
    local input
    
    if [ "$required" = "false" ]; then
        # Optional field - allow empty input
        read -p "$prompt (optional): " input
        echo "$input"
    elif [ -n "$default" ]; then
        read -p "$prompt [$default]: " input
        echo "${input:-$default}"
    else
        while [ -z "$input" ]; do
            read -p "$prompt: " input
        done
        echo "$input"
    fi
}

# Function to ask a yes/no question, empty input means yes
get_confirmation() {
    local prompt=$1
    local input

    while true; do
        read -p "$prompt (Y/n): " input
        case "$input" in
            ""|[Yy]) echo true; return ;;
            [Nn]) echo false; return ;;
        esac
        print_color "$RED" "Invalid input. Please enter y or n." >&2
    done
}

# Function to get PCB templates
get_pcb_templates() {
    local hardware_path=$1
    local templates=()
    local display_names=()
    
    # Parse available template files
    if [ -d "$hardware_path" ]; then
        while IFS= read -r -d '' file; do
            filename=$(basename "$file")
            # Pattern: Template - manufacturer_thickness_x-layer.kicad_pcb
            # Example: Template - pcbway_1.6mm_2-layer.kicad_pcb
            if [[ $filename =~ ^Template\ -\ ([^_]+)_([^_]+)_([0-9]+)-layer\.kicad_pcb$ ]]; then
                manufacturer="${BASH_REMATCH[1]}"
                thickness="${BASH_REMATCH[2]}"
                layers="${BASH_REMATCH[3]}"
                
                templates+=("$filename|$manufacturer|$thickness|$layers")
                display_names+=("$manufacturer - $thickness - $layers layers")
            fi
        done < <(find "$hardware_path" -maxdepth 1 -name "Template - *.kicad_pcb" -print0 | LC_ALL=C sort -z)
    fi
    
    # Export arrays for use in main script
    printf '%s\n' "${templates[@]}"
}

# Function to show PCB template menu
show_pcb_template_menu() {
    local -a templates=("$@")
    
    print_color "$BLUE" "\n=== Select PCB Template ===" >&2
    
    for i in "${!templates[@]}"; do
        IFS='|' read -r filename manufacturer thickness layers <<< "${templates[$i]}"
        local display_name="$manufacturer - $thickness - $layers layers"
        echo "$((i + 1)). $display_name" >&2
    done
    
    local selection
    while true; do
        read -p $'\nEnter selection (1-'"${#templates[@]}"'): ' selection
        if [[ "$selection" =~ ^[0-9]+$ ]] && [ "$selection" -ge 1 ] && [ "$selection" -le "${#templates[@]}" ]; then
            break
        fi
        print_color "$RED" "Invalid selection. Please enter a number between 1 and ${#templates[@]}." >&2
    done
    
    echo "$((selection - 1))"
}

# Function to show project type menu
show_project_type_menu() {
    print_color "$BLUE" "\n=== Select Project Type ===" >&2
    echo "1. Hardware (KiCad project)" >&2
    echo "2. Hardware with PlatformIO firmware (ESP32, ESP-IDF)" >&2
    echo "3. PlatformIO firmware (ESP32, ESP-IDF)" >&2
    echo "4. ESP-IDF component" >&2

    local selection
    while true; do
        read -p $'\nEnter selection (1-4) [1]: ' selection
        selection="${selection:-1}"
        if [[ "$selection" =~ ^[1-4]$ ]]; then
            break
        fi
        print_color "$RED" "Invalid selection. Please enter a number between 1 and 4." >&2
    done

    echo "$selection"
}

# Function to apply the project type: keeps the selected firmware profile and
# removes the directories and workflows of the other project types
apply_project_type() {
    local param_has_hardware=$1
    local param_firmware_profile=$2
    local param_git_repo_lower=$3

    local workflows_dir=".github/workflows"
    local profile_path="firmware/$param_firmware_profile"

    if [ ! -d "$profile_path" ]; then
        print_color "$RED" "Firmware profile not found: $profile_path"
        exit 1
    fi

    # Hardware: KiCad project, hardware workflows and the release skills
    if [ "$param_has_hardware" != true ]; then
        rm -rf hardware cad 3d-print .github/skills .claude/skills
        # .claude only contains the pointers to the skills
        if [ -d ".claude" ] && [ -z "$(ls -A .claude)" ]; then
            rmdir .claude
        fi
        rm -f "$workflows_dir"/hw-*.yaml
        print_color "$GREEN" "Removed hardware directories, workflows and skills"
    fi

    # Workflows of the firmware profiles that are not used
    if [ "$param_firmware_profile" != "platformio" ]; then
        rm -f "$workflows_dir/fw-platformio.yaml"
    fi
    if [ "$param_firmware_profile" != "esp-idf-component" ]; then
        rm -f "$workflows_dir"/fw-esp-component*.yaml
    fi

    if [ "$param_firmware_profile" = "esp-idf-component" ]; then
        # The component is the repository root, the profile brings its own
        # README.md, CHANGELOG.md and .gitignore
        rm -f README.md .gitignore
        cp -a "$profile_path/." .
        rm -rf firmware

        # Name the sources after the component
        mv "include/template.h" "include/$param_git_repo_lower.h"
        mv "src/template.c" "src/$param_git_repo_lower.c"

        if [ -f "$workflows_dir/fw-format.yaml" ]; then
            sed -i "s|^  source_dirs: .*|  source_dirs: src include examples|" "$workflows_dir/fw-format.yaml"
        fi
    else
        # The selected profile becomes the content of firmware/
        local profile_dir
        for profile_dir in firmware/*/; do
            if [ "${profile_dir%/}" != "$profile_path" ]; then
                rm -rf "$profile_dir"
            fi
        done
        cp -a "$profile_path/." firmware/
        rm -rf "$profile_path"
    fi

    # README badges of removed workflows
    if [ -f "README.md" ]; then
        local workflow_name
        for workflow_name in hw-pcb.yaml fw-platformio.yaml fw-esp-component.yaml; do
            if [ ! -f "$workflows_dir/$workflow_name" ]; then
                sed -i "/actions\/workflows\/$workflow_name/d" "README.md"
            fi
        done
        if [ "$param_has_hardware" != true ]; then
            sed -i '/^- \*\*`\(3d-print\|cad\|\${BOARD_NAME_LOWER}\)`\*\*/d' "README.md"
        fi
    fi

    print_color "$GREEN" "Applied project type (firmware profile: $param_firmware_profile)"
}

# Function to escape a text for a JSON string
escape_json() {
    local text=$1
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    echo "$text"
}

# Function to configure the website of the project (GitHub Pages, GitLab Pages).
# The content is defined in docs/pages.json, without a website its files are removed
configure_website() {
    local param_hardware=$1
    local param_software=$2
    local param_firmware_profile=$3
    local param_project_name=$4
    local param_description=$5

    if [ "$param_hardware" != true ] && [ "$param_software" != true ]; then
        rm -rf docs
        rm -f scripts/python/build-pages.py .github/workflows/docs-*.yaml
        # README badge with the link to the website and entry of the directory
        if [ -f "README.md" ]; then
            sed -i -e '/\.github\.io\/\${GIT_REPO}\//d' -e '/^- \*\*`docs`\*\*/d' "README.md"
        fi
        print_color "$GREEN" "Removed the project website"
        return
    fi

    # The ESP-IDF component documents itself in the README.md
    local documents=""
    if [ "$param_software" = true ]; then
        if [ "$param_firmware_profile" = "esp-idf-component" ]; then
            documents='
        "README.md"
    '
        else
            documents='
        "firmware/docs/index.adoc",
        "firmware/docs/*.adoc"
    '
        fi
    fi

    mkdir -p docs
    cat > "docs/pages.json" << EOF
{
    "name": "$(escape_json "$param_project_name")",
    "description": "$(escape_json "$param_description")",
    "hardware": $param_hardware,
    "documents": [$documents]
}
EOF
    print_color "$GREEN" "Configured the project website: docs/pages.json"
}

# Function to show license menu
show_license_menu() {
    print_color "$BLUE" "\n=== Select Open Source License ===" >&2
    echo "1. MIT" >&2
    echo "2. Apache 2.0" >&2
    echo "3. GPL 3.0" >&2
    echo "4. LGPL 3.0" >&2
    echo "5. BSD 2-Clause" >&2
    echo "6. BSD 3-Clause" >&2
    echo "7. MPL 2.0" >&2
    echo "8. AGPL 3.0" >&2
    echo "9. Unlicense" >&2
    echo "10. CC0 1.0" >&2
    echo "11. None" >&2
    
    local selection
    while true; do
        read -p $'\nEnter selection (1-11): ' selection
        if [[ "$selection" =~ ^[1-9]$|^1[01]$ ]]; then
            break
        fi
        print_color "$RED" "Invalid selection. Please enter a number between 1 and 11." >&2
    done
    
    echo "$selection"
}

# Function to get license info
get_license_info() {
    local selection=$1
    
    case $selection in
        1) echo "MIT|MIT-yellow|mit" ;;
        2) echo "Apache 2.0|Apache%202.0-blue|apache-2-0" ;;
        3) echo "GPL 3.0|GPL%203.0-blue|gpl-3-0" ;;
        4) echo "LGPL 3.0|LGPL%203.0-blue|lgpl-3-0" ;;
        5) echo "BSD 2-Clause|BSD%202--Clause-orange|bsd-2-clause" ;;
        6) echo "BSD 3-Clause|BSD%203--Clause-orange|bsd-3-clause" ;;
        7) echo "MPL 2.0|MPL%202.0-brightgreen|mpl-2-0" ;;
        8) echo "AGPL 3.0|AGPL%203.0-blue|agpl-3-0" ;;
        9) echo "Unlicense|Unlicense-blue|unlicense" ;;
        10) echo "CC0 1.0|CC0%201.0-lightgrey|cc0-1-0" ;;
        11) echo "None||" ;;
    esac
}

# Function to update KiCad text variables in .kicad_pro file
update_kicad_text_variables() {
    local kicad_pro_file=$1
    local param_project_name=$2
    local param_board_name=$3
    local param_designer=$4
    local param_company=$5
    local param_date=$6
    local param_revision=$7
    local param_git_url=$8
    
    if [ ! -f "$kicad_pro_file" ]; then
        print_color "$YELLOW" "Warning: KiCad project file not found: $kicad_pro_file"
        return
    fi
    
    # Find available Python command (try python3 first, then python)
    PYTHON_CMD=""
    if command -v python3 &> /dev/null && python3 -c "import json" 2>/dev/null; then
        PYTHON_CMD="python3"
    elif command -v python &> /dev/null && python -c "import json" 2>/dev/null; then
        PYTHON_CMD="python"
    fi
    
    if [ -z "$PYTHON_CMD" ]; then
        print_color "$RED" "Error: Python is not installed or not working properly."
        print_color "$YELLOW" "Please install Python 3 from https://www.python.org/downloads/"
        print_color "$YELLOW" "Make sure to check 'Add Python to PATH' during installation."
        exit 1
    fi
    
    # Set company value, use empty string if not provided
    local company_value="${param_company:-}"
    local date_num=$(date +%Y-%m-%d)
    
    # Use Python to update JSON
    $PYTHON_CMD << EOF
import json
import sys

try:
    # Read the JSON file
    with open('$kicad_pro_file', 'r', encoding='utf-8') as f:
        data = json.load(f)
    
    # Ensure text_variables exists
    if 'text_variables' not in data:
        data['text_variables'] = {}
    
    # Update text_variables
    data['text_variables']['PROJECT_NAME'] = '$param_project_name'
    data['text_variables']['BOARD_NAME'] = '$param_board_name'
    data['text_variables']['DESIGNER'] = '$param_designer'
    data['text_variables']['COMPANY'] = '$company_value'
    data['text_variables']['RELEASE_DATE'] = '$param_date'
    data['text_variables']['RELEASE_DATE_NUM'] = '$date_num'
    data['text_variables']['REVISION'] = '$param_revision'
    data['text_variables']['GIT_URL'] = '$param_git_url'

    # Replace the references to the template project name
    if isinstance(data.get('meta'), dict) and 'filename' in data['meta']:
        data['meta']['filename'] = '$param_board_name.kicad_pro'
    for sheet in (data.get('schematic') or {}).get('top_level_sheets') or []:
        if sheet.get('filename') == 'Template.kicad_sch':
            sheet['filename'] = '$param_board_name.kicad_sch'
        if sheet.get('name') == 'Template':
            sheet['name'] = '$param_board_name'
    for sheet in data.get('sheets') or []:
        if len(sheet) > 1 and sheet[1] == 'Template':
            sheet[1] = '$param_board_name'
    
    # Write back to file with proper formatting
    with open('$kicad_pro_file', 'w', encoding='utf-8') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    
    sys.exit(0)
except Exception as e:
    print(f'ERROR: {e}', file=sys.stderr)
    sys.exit(1)
EOF
    
    if [ $? -eq 0 ]; then
        print_color "$GREEN" "Updated text_variables in: $kicad_pro_file"
    else
        print_color "$RED" "Failed to update text_variables in: $kicad_pro_file"
    fi
}

# Function to download and create license file
download_license() {
    local license_key=$1
    local destination=$2
    local year=$3
    local copyright_holder=$4
    
    if [ -z "$license_key" ] || [ "$license_key" = "none" ]; then
        print_color "$YELLOW" "No license selected, skipping license file creation"
        return
    fi
    
    # The key is the name of the license at opensource.org (gpl-3-0), the file is
    # named after the SPDX identifier (gpl-3.0)
    local license_id="${license_key/%-0/.0}"
    local url="https://raw.githubusercontent.com/github/choosealicense.com/gh-pages/_licenses/${license_id}.txt"
    local license_text
    
    # -f: an HTTP error must not end up as license text
    if license_text=$(curl -fsSL "$url" 2>/dev/null) && [ -n "$license_text" ]; then
        # Replace placeholders
        license_text=${license_text//\[year\]/"$year"}
        license_text=${license_text//\[fullname\]/"$copyright_holder"}
        # Remove the description of the license (YAML front matter) before the text
        printf '%s\n' "$license_text" | awk '
            NR == 1 && /^---$/ { state = 1; next }
            state == 1 { if (/^---$/) state = 2; next }
            state == 2 && /^$/ { next }
            { state = 0; print }
        ' > "$destination"
        print_color "$GREEN" "License file created: $destination"
    else
        print_color "$YELLOW" "Failed to download license template from $url"
        print_color "$YELLOW" "Creating placeholder license file"
        cat > "$destination" << EOF
License: $license_key

Copyright (c) $year $copyright_holder

All rights reserved.
EOF
        print_color "$GREEN" "Placeholder license file created: $destination"
    fi
}

# Function to replace all variable placeholders in template files
replace_all_variables() {
    local param_project_path=$1
    local param_project_name=$2
    local param_board_name=$3
    local param_designer=$4
    local param_company=$5
    local param_revision=$6
    local param_git_url=$7
    local param_master_branch=$8
    local param_email=$9
    local param_git_user=${10}
    local param_git_repo=${11}
    
    # Files to skip (already handled or binary)
    local skip_extensions=(".kicad_pcb" ".kicad_sch" ".kicad_pro" ".kicad_prl" ".kicad_wks" ".png" ".jpg" ".jpeg" ".gif" ".pdf" ".zip" ".tar.gz" ".o" ".so" ".dll" ".exe")
    local skip_dirs=("__pycache__" ".git" ".svn" "node_modules")
    
    # Get current dates
    local release_date=$(date +%d-%b-%Y)
    local release_date_num=$(date +%Y-%m-%d)
    
    # Company value (empty string if not provided)
    local company_value="${param_company:-}"
    
    # Create lowercase anchor for Markdown ToC
    local project_name_anchor=$(echo "$param_project_name" | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | sed 's/[^a-z0-9-]//g')
    local board_name_anchor=$(echo "$param_board_name" | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | sed 's/[^a-z0-9-]//g')
    local board_name_lower=$(echo "$param_board_name" | tr '[:upper:]' '[:lower:]')

    # Repository name as C identifier (file names, functions, CMake variables)
    local git_repo_lower=$(echo "$param_git_repo" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
    local git_repo_upper=$(echo "$param_git_repo" | tr '[:lower:]' '[:upper:]' | tr '-' '_')
    
    print_color "$BLUE" "Replacing variables in all template files..."
    
    # Find all text files recursively
    while IFS= read -r -d '' file; do
        # Get file extension
        local ext="${file##*.}"
        local filename=$(basename "$file")
        
        # Skip backup files
        if [[ "$filename" =~ ~$ ]] || [[ "$filename" =~ \.bak$ ]]; then
            continue
        fi
        
        # Skip based on extension
        local skip=false
        for skip_ext in "${skip_extensions[@]}"; do
            if [[ "$file" == *"$skip_ext" ]]; then
                skip=true
                break
            fi
        done
        
        if [ "$skip" = true ]; then
            continue
        fi
        
        # Try to process as text file
        if file "$file" | grep -q "text"; then
            # Replace all variables
            sed -i "s|\${PROJECT_NAME}|$param_project_name|g" "$file" 2>/dev/null || true
            sed -i "s|\${BOARD_NAME}|$param_board_name|g" "$file" 2>/dev/null || true
            sed -i "s|\${DESIGNER}|$param_designer|g" "$file" 2>/dev/null || true
            sed -i "s|\${COMPANY}|$company_value|g" "$file" 2>/dev/null || true
            sed -i "s|\${REVISION}|$param_revision|g" "$file" 2>/dev/null || true
            sed -i "s|\${RELEASE_DATE}|$release_date|g" "$file" 2>/dev/null || true
            sed -i "s|\${RELEASE_DATE_NUM}|$release_date_num|g" "$file" 2>/dev/null || true
            sed -i "s|\${PROJECT_NAME_ANCHOR}|$project_name_anchor|g" "$file" 2>/dev/null || true
            sed -i "s|\${BOARD_NAME_ANCHOR}|$board_name_anchor|g" "$file" 2>/dev/null || true
            sed -i "s|\${BOARD_NAME_LOWER}|$board_name_lower|g" "$file" 2>/dev/null || true
            sed -i "s|\${MASTER_BRANCH}|$param_master_branch|g" "$file" 2>/dev/null || true
            sed -i "s|\${EMAIL}|$param_email|g" "$file" 2>/dev/null || true
            sed -i "s|\${GIT_USER}|$param_git_user|g" "$file" 2>/dev/null || true
            sed -i "s|\${GIT_REPO}|$param_git_repo|g" "$file" 2>/dev/null || true
            sed -i "s|\${GIT_REPO_LOWER}|$git_repo_lower|g" "$file" 2>/dev/null || true
            sed -i "s|\${GIT_REPO_UPPER}|$git_repo_upper|g" "$file" 2>/dev/null || true
            sed -i "s|\${GIT_URL}|${param_git_url%.git}|g" "$file" 2>/dev/null || true
            
            # Shell compatibility format
            sed -i "s|\"\$Project\"|$param_project_name|g" "$file" 2>/dev/null || true
            sed -i "s|\"\$Designer\"|$param_designer|g" "$file" 2>/dev/null || true
            sed -i "s|\"\$Email\"|$param_email|g" "$file" 2>/dev/null || true
            sed -i "s|\"\$User\"|$param_git_user|g" "$file" 2>/dev/null || true
        fi
    done < <(find "$param_project_path" -type f ! -path "*/.git/*" ! -path "*/__pycache__/*" ! -path "*/node_modules/*" -print0)
    
    print_color "$GREEN" "Completed variable replacement in template files"
}

# Main Script
print_color "$BLUE" "========================================"
print_color "$BLUE" "  KiCad Project Initialization Script  "
print_color "$BLUE" "========================================"

# Step 1: Get project information
PROJECT_NAME=$(get_input "Enter project name" "")
BOARD_NAME=$(get_input "Enter KiCad board name" "$PROJECT_NAME")
DESIGNER=$(get_input "Enter designer name" "")
EMAIL=$(get_input "Enter designer email" "")
GIT_URL=$(get_input "Enter GitHub repository URL (e.g., https://github.com/user/repo)" "")

# Parse GitHub user and repo from URL
if [[ $GIT_URL =~ github\.com[:/]([^/]+)/([^/\.]+) ]]; then
    GIT_USER="${BASH_REMATCH[1]}"
    GIT_REPO="${BASH_REMATCH[2]}"
else
    print_color "$RED" "Invalid GitHub URL format"
    exit 1
fi

# Use the plain repository URL everywhere (links are built from it)
GIT_URL="${GIT_URL%/}"
GIT_URL="${GIT_URL%.git}"

COMPANY=$(get_input "Enter company name" "" false)

MASTER_BRANCH=$(get_input "Enter main branch name" "main" true)

TARGET_DIR=$(get_input "Enter target directory for project" "$(pwd)" true)

PROJECT_TYPE=$(show_project_type_menu)
case "$PROJECT_TYPE" in
    1) PROJECT_TYPE_NAME="Hardware"; HAS_HARDWARE=true; FIRMWARE_PROFILE="blank" ;;
    2) PROJECT_TYPE_NAME="Hardware with PlatformIO firmware"; HAS_HARDWARE=true; FIRMWARE_PROFILE="platformio" ;;
    3) PROJECT_TYPE_NAME="PlatformIO firmware"; HAS_HARDWARE=false; FIRMWARE_PROFILE="platformio" ;;
    4) PROJECT_TYPE_NAME="ESP-IDF component"; HAS_HARDWARE=false; FIRMWARE_PROFILE="esp-idf-component" ;;
esac
print_color "$GREEN" "Selected project type: $PROJECT_TYPE_NAME"

# Step 2: Determine KiCad library path
# Script is in Scripts/ folder, template is one level up
SCRIPT_DIR="$(dirname "$0")"
KICAD_LIBRARY="${KICAD_LIBRARY:-$(dirname "$SCRIPT_DIR")}"
TEMPLATE_PATH="$KICAD_LIBRARY/Template-Project"

if [ ! -d "$TEMPLATE_PATH" ]; then
    print_color "$RED" "Template directory not found: $TEMPLATE_PATH"
    print_color "$YELLOW" "Expected path: $TEMPLATE_PATH"
    print_color "$YELLOW" "Make sure Template-Project exists in the KiCad root directory"
    exit 1
fi

print_color "$GREEN" "Using template from: $TEMPLATE_PATH"

if [ "$HAS_HARDWARE" = true ]; then
    # Step 2b: Select PCB template
    print_color "$BLUE" "\nScanning for PCB templates..."
    mapfile -t PCB_TEMPLATES < <(get_pcb_templates "$TEMPLATE_PATH/hardware")

    if [ ${#PCB_TEMPLATES[@]} -eq 0 ]; then
        print_color "$RED" "No PCB templates found in template directory"
        exit 1
    fi

    SELECTED_INDEX=$(show_pcb_template_menu "${PCB_TEMPLATES[@]}")
    SELECTED_PCB_TEMPLATE="${PCB_TEMPLATES[$SELECTED_INDEX]}"

    IFS='|' read -r PCB_FILENAME PCB_MANUFACTURER PCB_THICKNESS PCB_LAYERS <<< "$SELECTED_PCB_TEMPLATE"

    print_color "$GREEN" "Selected PCB template: $PCB_MANUFACTURER - $PCB_THICKNESS - $PCB_LAYERS layers"
fi

# Step 2c: Select the content of the project website
WEBSITE_HARDWARE=false
if [ "$HAS_HARDWARE" = true ]; then
    WEBSITE_HARDWARE=$(get_confirmation "Publish the hardware documentation on the project website?")
fi
WEBSITE_SOFTWARE=$(get_confirmation "Publish the software documentation on the project website?")
PROJECT_DESCRIPTION=""
if [ "$WEBSITE_HARDWARE" = true ] || [ "$WEBSITE_SOFTWARE" = true ]; then
    PROJECT_DESCRIPTION=$(get_input "Enter project description for the website" "" false)
fi

# Create lowercase versions for directory names
PROJECT_NAME_ANCHOR=$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | sed 's/[^a-z0-9-]//g')
BOARD_NAME_ANCHOR=$(echo "$BOARD_NAME" | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | sed 's/[^a-z0-9-]//g')
BOARD_NAME_LOWER=$(echo "$BOARD_NAME" | tr '[:upper:]' '[:lower:]')
GIT_REPO_LOWER=$(echo "$GIT_REPO" | tr '[:upper:]' '[:lower:]' | tr '-' '_')

# Step 3: Create project directory
print_color "$BLUE" "\nCreating project directory: $PROJECT_NAME"
PROJECT_PATH="$TARGET_DIR/$PROJECT_NAME"

mkdir -p "$TARGET_DIR"

if [ -d "$PROJECT_PATH" ]; then
    print_color "$RED" "Directory '$PROJECT_PATH' already exists!"
    exit 1
fi

cp -r "$TEMPLATE_PATH" "$PROJECT_PATH"
cd "$PROJECT_PATH"

# Remove .git from copied template to avoid conflicts. It is a directory in a
# regular clone and a file (gitdir link) when the template is a submodule.
if [ -e ".git" ]; then
    rm -rf ".git"
    print_color "$GREEN" "Removed .git from template"
fi

# Remove local KiCad files (backups, footprint cache, local settings, lock files)
# copied from the template
rm -rf hardware/*-backups
rm -f hardware/fp-info-cache hardware/*.kicad_prl hardware/*.lck
print_color "$GREEN" "Removed local KiCad files from template"

# Step 3a: Apply the project type
print_color "$BLUE" "Applying project type: $PROJECT_TYPE_NAME"
apply_project_type "$HAS_HARDWARE" "$FIRMWARE_PROFILE" "$GIT_REPO_LOWER"

# Configure the project website
configure_website "$WEBSITE_HARDWARE" "$WEBSITE_SOFTWARE" "$FIRMWARE_PROFILE" "$PROJECT_NAME" "$PROJECT_DESCRIPTION"

if [ "$HAS_HARDWARE" = true ]; then
    # Step 3b: Replace PCB template with selected one and remove all other templates
    print_color "$BLUE" "Applying PCB template: $PCB_FILENAME"
    SOURCE_PCB="$PCB_FILENAME"
    TARGET_PCB="Template.kicad_pcb"

    # Navigate to hardware directory
    cd hardware

    # Copy selected template to Template.kicad_pcb
    if [ -f "$SOURCE_PCB" ]; then
        cp "$SOURCE_PCB" "$TARGET_PCB"
        print_color "$GREEN" "Applied PCB template: $PCB_MANUFACTURER - $PCB_THICKNESS - $PCB_LAYERS layers"
    else
        print_color "$RED" "Error: Selected template file not found: $SOURCE_PCB"
        exit 1
    fi

    # Remove all Template - * files related to PCB templates (.kicad_pcb, .kicad_pro, .kicad_prl)
    find . -maxdepth 1 \( -name "Template - *.kicad_pcb" -o -name "Template - *.kicad_pro" \) -type f -delete
    print_color "$GREEN" "Cleaned up unused PCB template files"

    # Set the board thickness of the selected template in the fabrication notes
    if [[ "$PCB_THICKNESS" =~ ^([0-9]+(\.[0-9]+)?)mm$ ]] && [ -f "Template.kicad_pro" ]; then
        local_board_thickness=$(LC_ALL=C printf '%.3f' "${BASH_REMATCH[1]}")
        sed -i -E "s/(BOARD THICKNESS(\\\\t)+)[0-9.]+ mm/\1$local_board_thickness mm/" "Template.kicad_pro"
        print_color "$GREEN" "Updated the board thickness in the fabrication notes"
    fi

    # Replace "Template" with BOARD_NAME in the PCB file
    print_color "$BLUE" "Updating board name in PCB file"
    if [ -f "$TARGET_PCB" ]; then
        sed -i "s/BOARD_NAME\" \"Template\"/BOARD_NAME\" \"$BOARD_NAME\"/g" "$TARGET_PCB"
        sed -i "s/PROJECT_NAME\" \"Template\"/PROJECT_NAME\" \"$PROJECT_NAME\"/g" "$TARGET_PCB"
        print_color "$GREEN" "Updated BOARD_NAME and PROJECT_NAME in PCB file"
    fi

    # Go back to project root
    cd ..
fi

# Remove VARIABLES.md from the project root
if [ -f "VARIABLES.md" ]; then
    rm -f "VARIABLES.md"
    print_color "$GREEN" "Removed VARIABLES.md from project"
fi

if [ "$HAS_HARDWARE" = true ]; then
    # Step 4: Rename hardware directory
    print_color "$BLUE" "Renaming 'hardware' directory to '$BOARD_NAME_LOWER'"
    if [ -d "hardware" ]; then
        mv "hardware" "$BOARD_NAME_LOWER"
    else
        print_color "$YELLOW" "Warning: 'hardware' directory not found"
    fi

    # Step 5: Rename KiCad project files
    print_color "$BLUE" "Renaming KiCad project files from 'Template' to '$BOARD_NAME'"
    if [ -d "$BOARD_NAME_LOWER" ]; then
        cd "$BOARD_NAME_LOWER"
        for file in Template.*; do
            if [ -f "$file" ]; then
                new_name="${file/Template/$BOARD_NAME}"
                mv "$file" "$new_name"
                print_color "$GREEN" "  Renamed: $file -> $new_name"
            fi
        done
    
        # Update Sheet Title in main schematic file
        MAIN_SCH="$BOARD_NAME.kicad_sch"
        if [ -f "$MAIN_SCH" ]; then
            sed -i "s/(title \"Template\")/(title \"$BOARD_NAME\")/g" "$MAIN_SCH"
            print_color "$GREEN" "  Updated Sheet Title in: $MAIN_SCH"
        fi

        # Sheet instances (page numbers) are stored per project name
        for sch in *.kicad_sch; do
            sed -i "s/(project \"Template\"/(project \"$BOARD_NAME\"/g" "$sch"
        done
        print_color "$GREEN" "  Updated project name in the schematic sheets"
    
        cd ..
    fi

    # Step 5b: Update KiCad text variables
    print_color "$BLUE" "Updating KiCad project text variables"
    KICAD_PRO_FILE="$BOARD_NAME_LOWER/$BOARD_NAME.kicad_pro"
    CURRENT_DATE=$(date +"%d-%b-%Y")
    COMPANY_VALUE="${COMPANY:-}"
    update_kicad_text_variables "$KICAD_PRO_FILE" "$PROJECT_NAME" "$BOARD_NAME" "$DESIGNER" "$COMPANY_VALUE" "$CURRENT_DATE" "1.0.0" "$GIT_URL"

    # Step 5c: Update kibot_main.yaml
    print_color "$BLUE" "Updating kibot_main.yaml"
    KIBOT_MAIN="$BOARD_NAME_LOWER/kibot_yaml/kibot_main.yaml"
    if [ -f "$KIBOT_MAIN" ]; then
        COMPANY_VALUE_KIBOT="${COMPANY:-}"
        sed -i "s/PROJECT_NAME: Project/PROJECT_NAME: $PROJECT_NAME/g" "$KIBOT_MAIN"
        sed -i "s/BOARD_NAME: Board/BOARD_NAME: $BOARD_NAME/g" "$KIBOT_MAIN"
        sed -i "s/COMPANY: Kampis-Elektroecke/COMPANY: $COMPANY_VALUE_KIBOT/g" "$KIBOT_MAIN"
        sed -i "s/DESIGNER: Daniel Kampert/DESIGNER: $DESIGNER/g" "$KIBOT_MAIN"
        sed -i "s|GIT_URL: 'https://github.com/Kampi/KiCad'|GIT_URL: '$GIT_URL'|g" "$KIBOT_MAIN"
        print_color "$GREEN" "Updated: $KIBOT_MAIN"
    fi
fi

# Step 6: Update .github/workflows files
print_color "$BLUE" "Updating .github/workflows files"
WORKFLOWS_DIR=".github/workflows"
if [ -d "$WORKFLOWS_DIR" ]; then
    for workflow_file in "$WORKFLOWS_DIR"/*.yaml; do
        if [ -f "$workflow_file" ]; then
            workflow_name=$(basename "$workflow_file")
            
            # Update all occurrences of master_branch
            sed -i "s/master_branch: main/master_branch: $MASTER_BRANCH/g" "$workflow_file"
            sed -i "s/master_branch: master/master_branch: $MASTER_BRANCH/g" "$workflow_file"
            
            # Update PCB-specific settings
            if [ "$workflow_name" = "hw-pcb.yaml" ]; then
                sed -i "s/kicad_board: Template-Project/kicad_board: $BOARD_NAME/g" "$workflow_file"
                sed -i "s/kibot_variant: PRELIMINARY/kibot_variant: DRAFT/g" "$workflow_file"
            fi
            
            # Update component_release settings
            if [ "$workflow_name" = "component_release.yaml" ]; then
                sed -i "s/\\\$PROJECT_NAME/$PROJECT_NAME/g" "$workflow_file"
                sed -i "s/\\\$NAMESPACE/$GIT_USER/g" "$workflow_file"
            fi
            
            print_color "$GREEN" "Updated: $workflow_name"
        fi
    done
fi

# Step 7: Select and add license
LICENSE_SELECTION=$(show_license_menu)
LICENSE_INFO=$(get_license_info "$LICENSE_SELECTION")
IFS='|' read -r LICENSE_NAME LICENSE_BADGE LICENSE_KEY <<< "$LICENSE_INFO"
CURRENT_YEAR=$(date +%Y)

if [ "$LICENSE_NAME" != "None" ]; then
    print_color "$BLUE" "\nAdding license files"
    
    # Add license to root
    download_license "$LICENSE_KEY" "LICENSE" "$CURRENT_YEAR" "$DESIGNER"
    
    # Add license to subdirectories
    for dir in docs cad "$BOARD_NAME_LOWER" 3d-print firmware; do
        if [ -d "$dir" ]; then
            download_license "$LICENSE_KEY" "$dir/LICENSE" "$CURRENT_YEAR" "$DESIGNER"
        fi
    done
fi

# Step 8: Update .github/.commit-msg-template
print_color "$BLUE" "Updating .github/.commit-msg-template"
COMMIT_TEMPLATE=".github/.commit-msg-template"
if [ -f "$COMMIT_TEMPLATE" ]; then
    sed -i "s/Signed-off-by:.*/Signed-off-by: $DESIGNER <$EMAIL>/g" "$COMMIT_TEMPLATE"
    print_color "$GREEN" "Updated: $COMMIT_TEMPLATE"
fi

# Step 9: Update README.md
print_color "$BLUE" "Updating README.md"
if [ -f "README.md" ]; then
    # Replace project name
    sed -i "s/\"\$Project\"/$PROJECT_NAME/g" "README.md"
    
    # Replace user, designer, and email
    sed -i "s/\"\$User\"/$GIT_USER/g" "README.md"
    sed -i "s/\"\$Designer\"/$DESIGNER/g" "README.md"
    sed -i "s/\"\$Email\"/$EMAIL/g" "README.md"
    
    # Update license badge placeholders
    if [ -n "$LICENSE_BADGE" ]; then
        display_badge="$LICENSE_BADGE"
        display_link="https://opensource.org/license/$LICENSE_KEY/"
    else
        display_badge="No-License-lightgrey"
        display_link="https://choosealicense.com/no-permission/"
    fi
    sed -i "s|\${LICENSE_BADGE}|$display_badge|g" "README.md"
    sed -i "s|\${LICENSE_LINK}|$display_link|g" "README.md"
    
    # Update GitHub URLs (remove .git extension if present)
    GIT_URL_CLEAN="${GIT_URL%.git}"
    sed -i "s|\${GIT_URL}|$GIT_URL_CLEAN|g" "README.md"
    sed -i "s|https://github.com/\"\$User\"/\"\$Project\"|$GIT_URL_CLEAN|g" "README.md"
    
    # Update ToC anchor (lowercase for markdown)
    PROJECT_LOWER=$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | tr ' ' '-' | sed 's/[^a-z0-9-]//g')
    sed -i "s/#\"\$project\"/#$PROJECT_LOWER/g" "README.md"
    
    print_color "$GREEN" "Updated: README.md"
fi

# Step 9b: Replace all variables in template files
replace_all_variables "$(pwd)" "$PROJECT_NAME" "$BOARD_NAME" "$DESIGNER" "$COMPANY" "1.0.0" "$GIT_URL" "$MASTER_BRANCH" "$EMAIL" "$GIT_USER" "$GIT_REPO"

# Step 9c: Create basic AsciiDoc documentation
print_color "$BLUE" "Creating AsciiDoc documentation"
DOCS_DIR="firmware/docs"
# The ESP-IDF component documents itself in the README.md
if [ "$FIRMWARE_PROFILE" != "esp-idf-component" ]; then
    mkdir -p "$DOCS_DIR"
fi
if [ -d "$DOCS_DIR" ]; then
    cat > "$DOCS_DIR/index.adoc" << EOF
= $PROJECT_NAME Documentation
$DESIGNER <$EMAIL>
v1.0, $(date +%Y-%m-%d)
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
|Company |${COMPANY:-N/A}
|Repository |$GIT_URL
|License |${LICENSE_NAME:-TBD}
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
|$(date +%Y-%m-%d)
|$DESIGNER
|Initial release

|===
EOF
    print_color "$GREEN" "Created: $DOCS_DIR/index.adoc"
fi

# Step 10: Initialize Git repository
print_color "$BLUE" "\nInitializing Git repository"
if git init 2>&1; then
    # Fix dubious ownership issues on network drives
    CURRENT_PATH=$(pwd)
    git config --global --add safe.directory "$CURRENT_PATH" 2>&1 || true

    git config user.name "$DESIGNER" 2>&1 || true
    git config user.email "$EMAIL" 2>&1 || true

    # Set commit message template (local)
    git config commit.template ".github/.commit-msg-template" 2>&1 || true
    print_color "$GREEN" "Set commit message template to .github/.commit-msg-template"

    # Set master as main branch
    git branch -M "$MASTER_BRANCH" 2>&1 || true
    print_color "$GREEN" "Set default branch to '$MASTER_BRANCH'"

    # Step 11: Add remote
    if git remote 2>&1 | grep -q '^origin$'; then
        git remote set-url origin "$GIT_URL" 2>&1 || true
        print_color "$GREEN" "Updated remote: $GIT_URL"
    else
        git remote add origin "$GIT_URL" 2>&1 || true
        print_color "$GREEN" "Added remote: $GIT_URL"
    fi

    # Step 12: Initial commit
    print_color "$BLUE" "Creating initial commit"
    git add . 2>&1 || true

    # Create commit message
    git commit -m "chore: Initialize project $PROJECT_NAME

Initial project setup with KiCad template structure

Signed-off-by: $DESIGNER <$EMAIL>" 2>&1 || true

    print_color "$GREEN" "Initial commit created"

    # Step 13: Push to GitHub
    print_color "$BLUE" "Pushing to GitHub"
    read -p "Push to GitHub now? (y/N): " push_confirm
    if [[ "$push_confirm" =~ ^[Yy]$ ]]; then
        git push -u origin "$MASTER_BRANCH" 2>&1 || true
        print_color "$GREEN" "Pushed to GitHub successfully"
    else
        print_color "$YELLOW" "Skipped push to GitHub. You can push later with: git push -u origin $MASTER_BRANCH"
    fi
else
    print_color "$RED" "Failed to initialize Git repository"
    print_color "$YELLOW" "Continuing without Git initialization..."
fi

# Summary
print_color "$GREEN" "\n========================================"
print_color "$GREEN" "  Project Initialization Complete!     "
print_color "$GREEN" "========================================"
print_color "$BLUE" "\nProject Details:"
print_color "$BLUE" "  Project Name: $PROJECT_NAME"
print_color "$BLUE" "  Project Type: $PROJECT_TYPE_NAME"
print_color "$BLUE" "  Board Name: $BOARD_NAME"
print_color "$BLUE" "  Designer: $DESIGNER <$EMAIL>"
print_color "$BLUE" "  Git URL: $GIT_URL"
print_color "$BLUE" "  License: $LICENSE_NAME"
print_color "$BLUE" "\nNext steps:"
print_color "$BLUE" "  1. cd $PROJECT_NAME"
print_color "$BLUE" "  2. Review and customize the project files"
print_color "$BLUE" "  3. Start developing!"
