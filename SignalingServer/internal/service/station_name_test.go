package service

import (
	"strings"
	"testing"
)

func TestCleanStationName(t *testing.T) {
	cases := map[string]string{
		"  PURE Thai\tCookhouse \n": "PURE Thai Cookhouse",
		"Main\x00POS":               "Main POS",
		"\n \t":                     "",
		"泰国菜 1号店":                   "泰国菜 1号店",
		strings.Repeat("é", 200):    strings.Repeat("é", maxStationNameLen),
		"bad\xffbyte":               "badbyte",
	}
	for in, want := range cases {
		if got := cleanStationName(in); got != want {
			t.Errorf("cleanStationName(%q) = %q, want %q", in, got, want)
		}
	}
}
