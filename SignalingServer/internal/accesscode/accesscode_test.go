package accesscode

import (
	"encoding/base64"
	"strings"
	"testing"
)

func testCipher(t *testing.T, fill string) *Cipher {
	t.Helper()
	c, err := NewCipher(base64.StdEncoding.EncodeToString([]byte(strings.Repeat(fill, 32))))
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestSealHidesTheCodeAndOpenReturnsIt(t *testing.T) {
	c := testCipher(t, "a")
	first, err := c.Seal("123456")
	if err != nil {
		t.Fatal(err)
	}
	second, _ := c.Seal("123456")
	if strings.Contains(first, "123456") || !isSealed(first) {
		t.Fatalf("not sealed: %q", first)
	}
	if first == second {
		t.Fatal("equal codes must not look equal in the database")
	}
	if got, err := c.Open(first); err != nil || got != "123456" {
		t.Fatalf("Open = %q, %v", got, err)
	}
}

func TestOpenReadsCodesFromBeforeEncryption(t *testing.T) {
	c := testCipher(t, "a")
	for _, v := range []string{"", "123456"} {
		if got, err := c.Open(v); err != nil || got != v {
			t.Fatalf("Open(%q) = %q, %v", v, got, err)
		}
	}
}

func TestOpenRejectsWrongKeyAndDamage(t *testing.T) {
	c := testCipher(t, "a")
	sealed, _ := c.Seal("123456")
	if _, err := testCipher(t, "b").Open(sealed); err == nil {
		t.Fatal("opened with the wrong key")
	}
	for _, v := range []string{sealedPrefix, sealedPrefix + "!!", sealed[:len(sealed)-8], sealedPrefix + "AAAA"} {
		if _, err := c.Open(v); err == nil {
			t.Fatalf("opened damaged value %q", v)
		}
	}
}

func TestNewCipherRejectsBadKeys(t *testing.T) {
	for _, key := range []string{"", "short", base64.StdEncoding.EncodeToString(make([]byte, 16))} {
		if _, err := NewCipher(key); err == nil {
			t.Fatalf("accepted key %q", key)
		}
	}
}
