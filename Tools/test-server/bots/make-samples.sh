#!/bin/sh
# Fills audio/ for the sound-quality bots, which play its files in name order:
#   10-speech.aiff     macOS `say` (22 kHz: nothing above 11 kHz, so dull at any bitrate)
#   20-piano.flac      lossless solo piano, public domain
#   30-orchestra.ogg   oboe and strings, CC0
# Add your own files next to them. Files already there are kept.
set -eu
cd "$(dirname "$0")/audio"

if [ ! -f 10-speech.aiff ]; then
  say -o 10-speech.aiff \
    "This is the Parley sound quality test. The quick brown fox jumps over the lazy dog. \
She sells sea shells by the sea shore. Sixty six sizzling sausages. \
Peter Piper picked a peck of pickled peppers. One, two, three, four, five, six, seven, eight, nine, ten."
fi

fetch() {  # file, url (Wikimedia Commons; licence on the file's page there)
  [ -f "$1" ] && return
  echo "downloading $1"
  curl -sfL -A "parley-test-tools/1.0" -o "$1.part" "$2" && mv "$1.part" "$1"
}
# Bach, Goldberg Variations, Variation 4, played by Shelley Katz
# https://commons.wikimedia.org/wiki/File:Bach,_J_S_-_Goldberg_Variations,_BWV988_-_05._Variation_4_(Shelley_Katz).flac
fetch 20-piano.flac "https://upload.wikimedia.org/wikipedia/commons/5/5d/Bach%2C_J_S_-_Goldberg_Variations%2C_BWV988_-_05._Variation_4_%28Shelley_Katz%29.flac"
# Albinoni, Oboe Concerto Op. 9 No. 2, I. Allegro e con presto (Musopen)
# https://commons.wikimedia.org/wiki/File:Albinoni,_Concerto_for_Oboe_and_Strings_No._2_in_D_minor,_Op._9,_I._Allegro_e_con_presto.ogg
fetch 30-orchestra.ogg "https://upload.wikimedia.org/wikipedia/commons/0/0c/Albinoni%2C_Concerto_for_Oboe_and_Strings_No._2_in_D_minor%2C_Op._9%2C_I._Allegro_e_con_presto.ogg"

ls -1 "$(pwd)"
