package proof

// Five ink columns per glyph, most significant column first. The slashed
// zero and flat-sided D keep the hexadecimal digits distinguishable.
var glyph = map[byte][7]byte{
	' ': {},
	'+': {0, 4, 4, 31, 4, 4, 0},
	'0': {14, 17, 19, 21, 25, 17, 14},
	'1': {4, 12, 4, 4, 4, 4, 14},
	'2': {14, 17, 1, 2, 4, 8, 31},
	'3': {30, 1, 1, 14, 1, 1, 30},
	'4': {2, 6, 10, 18, 31, 2, 2},
	'5': {31, 16, 16, 30, 1, 1, 30},
	'6': {14, 16, 16, 30, 17, 17, 14},
	'7': {31, 1, 2, 2, 4, 4, 8},
	'8': {14, 17, 17, 14, 17, 17, 14},
	'9': {14, 17, 17, 15, 1, 1, 14},
	'A': {14, 17, 17, 31, 17, 17, 17},
	'B': {30, 17, 17, 30, 17, 17, 30},
	'C': {15, 16, 16, 16, 16, 16, 15},
	'D': {30, 17, 17, 17, 17, 17, 30},
	'E': {31, 16, 16, 30, 16, 16, 31},
	'F': {31, 16, 16, 30, 16, 16, 16},
	'I': {14, 4, 4, 4, 4, 4, 14},
	'M': {17, 27, 21, 21, 17, 17, 17},
	'N': {17, 25, 25, 21, 19, 19, 17},
	'O': {14, 17, 17, 17, 17, 17, 14},
	'R': {30, 17, 17, 30, 20, 18, 17},
	'S': {15, 16, 16, 14, 1, 1, 30},
	'T': {31, 4, 4, 4, 4, 4, 4},
	'U': {17, 17, 17, 17, 17, 17, 14},
	'W': {17, 17, 17, 21, 21, 27, 17},
}

func span(s string, scale int) int {
	return (6*len(s) - 1) * scale
}

func (t ticket) center(s string, cx, y, scale int) {
	t.text(s, cx-span(s, scale)/2, y, scale)
}

func (t ticket) text(s string, x, y, scale int) {
	for i := 0; i < len(s); i++ {
		for row, bits := range glyph[s[i]] {
			for col := 0; col < 5; col++ {
				if bits&(16>>col) != 0 {
					t.ink(x+col*scale, y+row*scale, scale, scale)
				}
			}
		}
		x += 6 * scale
	}
}
