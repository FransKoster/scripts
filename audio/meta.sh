#! /bin/zsh

# This script uses metaflac to extract ALBUMARTIST from FLAC files in the current directory and its subdirectories.
# If it does not exist it will use ARTIST to create the ALBUMARTIST tag.

for file in **/*.flac; do
    if metaflac --show-tag=ALBUMARTIST "$file" | grep -q "ALBUMARTIST"; then
        echo "ALBUMARTIST already exists for $file"
    else
        artist=$(metaflac --show-tag=ARTIST "$file" | sed 's/ARTIST=//')
        if [ -n "$artist" ]; then
            metaflac --set-tag="ALBUMARTIST=$artist" "$file"
            echo "Set ALBUMARTIST to $artist for $file"
        else
            echo "No ARTIST tag found for $file, skipping."
        fi
    fi
done
