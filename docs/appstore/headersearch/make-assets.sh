#!/bin/zsh
# Mock up App Store header (3840x1646) and search results (3840x2560) assets.
set -euo pipefail
REPO=${0:A:h:h:h:h}
OUT=${0:A:h}
TMP=$(mktemp -d); trap "rm -rf $TMP" EXIT
# outputs land next to this script
FONT=/System/Library/Fonts/SFNS.ttf

# extend_scene <logo> <scale_px> <W> <H> <out>
# Scales the square scene, centres it on a WxH canvas, fills the rest by
# stretching the edge pixels, softens that fill, and feathers the seam.
extend_scene() {
  local logo=$1 s=$2 W=$3 H=$4 out=$5
  local ox=$(( (W - s) / 2 )) oy=$(( (H - s) / 2 ))
  magick $logo -resize ${s}x${s} $TMP/scaled.png
  # background: per-row average of the art's left strip (sky, horizon, water,
  # no goose or log), stretched to the full width, so the bands continue
  magick $TMP/scaled.png -crop $(( s / 10 ))x${s}+0+0 +repage -resize 1x${s}! \
    -resize ${W}x${s}! -background none -gravity center -extent ${W}x${H} $TMP/bg.png
  # feathered mask: a smooth horizontal ramp over the outer 15% each side
  local f=$(( s * 15 / 100 ))
  magick -size ${s}x1 xc: -fx "ramp=min(1,min(i,w-1-i)/$f); ramp*ramp*(3-2*ramp)" \
    -scale ${s}x${s}! $TMP/mask.png
  magick $TMP/scaled.png $TMP/mask.png -alpha off -compose CopyOpacity -composite $TMP/fg.png
  magick $TMP/bg.png $TMP/fg.png -geometry +${ox}+${oy} -compose Over -composite \
    -alpha off -strip $out
}

# framed <screenshot> <width> <out> : rounded corners + soft shadow
framed() {
  local shot=$1 w=$2 out=$3
  magick $shot -resize ${w}x $TMP/s.png
  local W=$(magick identify -format %w $TMP/s.png) H=$(magick identify -format %h $TMP/s.png)
  local r=$(( w / 28 ))
  magick -size ${W}x${H} xc:black -fill white -draw "roundrectangle 0,0 $((W-1)),$((H-1)) $r,$r" $TMP/rmask.png
  magick $TMP/s.png $TMP/rmask.png -alpha off -compose CopyOpacity -composite $TMP/rounded.png
  magick $TMP/rounded.png \( +clone -background black -shadow 45x25+0+30 \) +swap \
    -background none -layers merge +repage $out
}

for mode in Light Dark; do
  logo=$REPO/docs/logos/Pondscroll_${mode}Logo.png
  m=${mode:l}

  # 1. Header 21:9. Scene at full height puts the goose inside Apple's
  #    centred 1646x661 safe area. No text: the icon and name sit below it.
  extend_scene $logo 1646 3840 1646 $OUT/header-$m.png

  # 2. Search results 3:2, scene only (also works if you tick "use header").
  extend_scene $logo 2560 3840 2560 $OUT/search-scene-$m.png

  # 3. Search results 3:2, app screenshot over a softened scene, with name.
  if [[ $m == light ]]; then shot=$REPO/docs/appstore/screenshots/ipad/01-feeds-and-articles.png; ink='#1d1d1f'; sub='#3a3a3c'
  else shot=$REPO/docs/appstore/screenshots/ipad/06-reader-dark.png; ink='#ffffff'; sub='#e5e5ea'; fi
  magick $logo -crop 102x1024+0+0 +repage -resize 1x2560! -resize 3840x2560! -fill "$([[ $m == light ]] && echo white || echo black)" \
    -colorize 10 $TMP/softbg.png
  framed $shot 1100 $TMP/framed.png
  # safe area is 2168x1030 at (836,765): text left half, screenshot right half
  magick $TMP/softbg.png \
    $TMP/framed.png -geometry +1900+850 -compose Over -composite \
    -font $FONT -fill "$ink" -pointsize 200 -annotate +836+1290 'Pondscroll' \
    -fill "$sub" -pointsize 84 -annotate +846+1420 'A minimal FreshRSS reader' \
    -alpha off -strip $OUT/search-app-$m.png
done


for f in $OUT/*.png; do echo "$(basename $f) $(magick identify -format '%wx%h %[channels]' $f)"; done
