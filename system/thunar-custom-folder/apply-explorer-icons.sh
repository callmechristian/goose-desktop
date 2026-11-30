#!/usr/bin/env bash
set -euo pipefail

# Use a full theme icon for personal folders Thunar cannot identify by name.
set_folder_icon() {
  local folder=$1 icon=$2
  if [[ ! -d $folder ]]; then
    printf 'Skipped missing folder: %s\n' "$folder" >&2
    return
  fi
  gio set -t string "$folder" metadata::thunar-custom-icon-name "$icon"
  gio set -t string "$folder" metadata::custom-icon-name "$icon"
}

set_folder_icon "$HOME/Projects" folder-goose-projects
set_folder_icon "$HOME/Notes" goose-folder-notes
set_folder_icon "$HOME/archive" goose-folder-archive
set_folder_icon "$HOME/Records" goose-folder-records
set_folder_icon "$HOME/Documents/Example" goose-folder-documents

# GTK symbolic loading fills the strokes of our outline SVGs. Thunar's regular
# toolbar icons preserve the intended Lucide and Arcticons geometry.
xfconf-query -c thunar -p /misc-symbolic-icons-in-toolbar --create --type bool --set false
