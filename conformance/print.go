/*
 * Copyright (c) 2026 Karagatan LLC.
 * SPDX-License-Identifier: Apache-2.0
 */

package main

import (
	"fmt"
	"math/rand"
	"os"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	val "go.arpabet.com/value"
)

// What Jsonify writes for text depends on which characters Go's
// strconv.IsPrint calls printable, which is a matter of the Unicode version
// of the Go release (go.mod names the toolchain, so that the corpus does not
// change with the Go that happens to run the generator). The Swift
// implementation carries the table of that release (GoPrint.swift, written by
// -swift-table) instead of asking the platform, whose tables are of another
// version on every platform and OS release.
//
//	isprint.tsv   unicode <version>, then <first> <last> per range, in hexadecimal
//	quote.tsv     <text> <Jsonify(Utf8(text))> <Jsonify of a map with the text as its key>

// printRanges returns the runs of runes that strconv.IsPrint reports printable.
func printRanges() [][2]rune {
	var ranges [][2]rune
	for r := rune(0); r <= unicode.MaxRune; r++ {
		if !strconv.IsPrint(r) {
			continue
		}
		if n := len(ranges); n > 0 && ranges[n-1][1] == r-1 {
			ranges[n-1][1] = r
		} else {
			ranges = append(ranges, [2]rune{r, r})
		}
	}
	return ranges
}

func isprintFile() []string {
	lines := []string{tsv("unicode", unicode.Version)}
	for _, x := range printRanges() {
		lines = append(lines, tsv(strconv.FormatInt(int64(x[0]), 16), strconv.FormatInt(int64(x[1]), 16)))
	}
	return lines
}

// quoteFile writes texts made of characters from every plane, with control
// characters, characters Go does not call printable and bytes that are not
// UTF-8 among them, and how Jsonify quotes them as a value and as a map key.
// It draws from a source of its own.
func quoteFile(seed int64, scale int) []string {
	r := rand.New(rand.NewSource(seed ^ 0x71756f7465))
	ranges := printRanges()
	anyRune := func() rune {
		for {
			c := rune(r.Intn(unicode.MaxRune + 1))
			if utf8.ValidRune(c) {
				return c
			}
		}
	}
	pick := func() string {
		switch r.Intn(10) {
		case 0:
			return string(rune(r.Intn(0x20))) // a control character
		case 1:
			return string([]rune{0x7f, 0x80, 0x9f, 0xa0, 0xad, 0x2028, 0x2029, 0xfeff, 0xfffd, 0xfffe, 0xffff, 0x10ffff}[r.Intn(12)])
		case 2:
			return string([]byte{byte(0x80 + r.Intn(0x80))}) // a byte that is not UTF-8
		case 3:
			// The encoding of a surrogate, which is not UTF-8 either.
			return string([]byte{0xed, byte(0xa0 + r.Intn(0x20)), byte(0x80 + r.Intn(0x40))})
		case 4, 5:
			// Either side of the edge of a printable range.
			x := ranges[r.Intn(len(ranges))]
			c := []rune{x[0] - 1, x[0], x[1], x[1] + 1}[r.Intn(4)]
			if !utf8.ValidRune(c) {
				c = x[0]
			}
			return string(c)
		case 6:
			return string(rune(0x20 + r.Intn(0x5f)))
		default:
			return string(anyRune())
		}
	}
	var lines []string
	for i := 0; i < 600*scale; i++ {
		var b strings.Builder
		for n := r.Intn(6); n >= 0; n-- {
			b.WriteString(pick())
		}
		text := b.String()
		key := val.ImmutableMapOf(map[string]val.Value{text: val.True})
		lines = append(lines, tsv(b64(text), b64(val.Jsonify(val.Utf8(text))), b64(val.Jsonify(key))))
	}
	return lines
}

// writeSwiftTable writes the Swift table of the printable ranges.
func writeSwiftTable(path string) {
	ranges := printRanges()
	var b strings.Builder
	b.WriteString(`// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// The characters Go's ` + "`strconv.IsPrint`" + ` calls printable, written by
/// ` + "`go run . -swift-table ../Sources/ArpabetValue/GoPrint.swift`" + ` in
/// conformance/ from the Go release that go.mod names. Do not edit.
enum GoPrint {

`)
	fmt.Fprintf(&b, "    /// The Unicode version of the table.\n    static let unicode = %q\n\n", unicode.Version)
	b.WriteString("    /// The first and the last character of each range of printable characters,\n    /// ascending.\n")
	b.WriteString("    static let ranges: [UInt32] = [\n")
	for i := 0; i < len(ranges); i += 4 {
		b.WriteString("       ")
		for j := i; j < i+4 && j < len(ranges); j++ {
			fmt.Fprintf(&b, " 0x%x, 0x%x,", ranges[j][0], ranges[j][1])
		}
		b.WriteString("\n")
	}
	b.WriteString("    ]\n}\n")
	if err := os.WriteFile(path, []byte(b.String()), 0o644); err != nil {
		panic(err)
	}
	fmt.Printf("%s: %d ranges of Unicode %s\n", path, len(ranges), unicode.Version)
}
