#!/bin/sh
# captcha_cmd for ejabberd: draws the digits in $1 as a GIF on stdout, without ImageMagick.
# Test-only: legible to a human, not hardened against OCR.
#
# The GIF is uncompressed: a clear code before every two pixels keeps every
# LZW code at 3 bits, so there is no dictionary to build.

case "$1" in
  '' | *[!0-9]*) echo "usage: $0 DIGITS" >&2; exit 1 ;;
esac

seed=$(od -A n -t u4 -N 4 /dev/urandom | tr -d ' ')

awk -v key="$1" -v seed="$seed" '
function code(c) {             # append one 3-bit code, LSB first
  acc += c * pow2[nbits]; nbits += 3
  while (nbits >= 8) { out[n++] = acc % 256; acc = int(acc / 256); nbits -= 8 }
}
function hex16(v) { return sprintf("%02x%02x", v % 256, int(v / 256)) }
BEGIN {
  srand(seed)
  acc = 0; nbits = 0; n = 0   # set explicitly: an unset nbits would index pow2[""], not pow2[0]
  for (i = 0; i < 16; i++) pow2[i] = 2 ^ i
  # 5x7 glyphs, row-major
  g[0] = "01110100011001110101110011000101110"
  g[1] = "00100011000010000100001000010001110"
  g[2] = "01110100010000100010001000100011111"
  g[3] = "11111000100010000010000011000101110"
  g[4] = "00010001100101010010111110001000010"
  g[5] = "11111100001111000001000011000101110"
  g[6] = "00110010001000011110100011000101110"
  g[7] = "11111000010001000100010000100001000"
  g[8] = "01110100011000101110100011000101110"
  g[9] = "01110100011000101111000010001001100"
  S = 4; GAP = 8; MX = 20; MY = 8; JIT = 14
  len = length(key)
  W = 2 * MX + len * 5 * S + (len - 1) * GAP
  H = 2 * MY + 7 * S + JIT
  for (y = 0; y < H; y++) for (x = 0; x < W; x++) px[y, x] = (rand() < 0.04)
  for (d = 0; d < len; d++) {
    glyph = g[substr(key, d + 1, 1) + 0]
    ox = MX + d * (5 * S + GAP); oy = MY + int(rand() * JIT)
    for (r = 0; r < 7; r++) for (c = 0; c < 5; c++)
      if (substr(glyph, r * 5 + c + 1, 1) == "1")
        for (dy = 0; dy < S; dy++) for (dx = 0; dx < S; dx++)
          px[oy + r * S + dy, ox + c * S + dx] = 1
  }
  total = W * H; k = 0
  for (y = 0; y < H; y++) for (x = 0; x < W; x++) {
    if (k % 2 == 0) code(4)
    code(px[y, x]); k++
  }
  code(5)
  if (nbits > 0) out[n++] = acc
  # header, 2-colour global table (white, black), image descriptor
  s = "474946383961" hex16(W) hex16(H) "800000" "ffffff000000"
  s = s "2c00000000" hex16(W) hex16(H) "00" "02"
  for (i = 0; i < n; i += 255) {
    m = (n - i > 255) ? 255 : n - i
    s = s sprintf("%02x", m)
    for (j = i; j < i + m; j++) s = s sprintf("%02x", out[j])
  }
  print s "003b"
}' | xxd -r -p
