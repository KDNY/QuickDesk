// Package accesscode keeps device access codes encrypted in the database.
//
// Codes are encrypted rather than hashed because an owner's signed-in apps
// read them back for one-click connect, and SPAKE2 needs the code itself on
// both ends. The key comes from ACCESS_CODE_KEY and is never stored in the
// database, so a copied database or backup reveals no codes.
package accesscode

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"log"
	"reflect"
	"strings"

	"gorm.io/gorm/schema"
)

// sealedPrefix marks an encrypted value; anything without it is a code
// written before encryption existed.
const sealedPrefix = "enc:v1:"

var (
	errBadKey = errors.New("must be 32 random bytes in base64 (openssl rand -base64 32)")
	errOpen   = errors.New("stored access code cannot be decrypted with this key")
)

// Cipher encrypts and decrypts access codes with AES-256-GCM.
type Cipher struct {
	aead cipher.AEAD
}

// NewCipher builds a Cipher from a base64-encoded 32-byte key.
func NewCipher(key string) (*Cipher, error) {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(key))
	if err != nil || len(raw) != 32 {
		return nil, errBadKey
	}
	block, err := aes.NewCipher(raw)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &Cipher{aead: aead}, nil
}

// Seal encrypts a code. "" (no code) stays "".
func (c *Cipher) Seal(code string) (string, error) {
	if code == "" {
		return "", nil
	}
	nonce := make([]byte, c.aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return "", err
	}
	return sealedPrefix + base64.StdEncoding.EncodeToString(c.aead.Seal(nonce, nonce, []byte(code), nil)), nil
}

// Open returns the code for a stored value. Values from before encryption
// are returned unchanged.
func (c *Cipher) Open(stored string) (string, error) {
	if !isSealed(stored) {
		return stored, nil
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(stored, sealedPrefix))
	if err != nil || len(raw) < c.aead.NonceSize() {
		return "", errOpen
	}
	n := c.aead.NonceSize()
	code, err := c.aead.Open(nil, raw[:n], raw[n:], nil)
	if err != nil {
		return "", errOpen
	}
	return string(code), nil
}

func isSealed(stored string) bool { return strings.HasPrefix(stored, sealedPrefix) }

// Register makes c the cipher behind `gorm:"serializer:accesscode"` fields.
// It must run before the first query on a model that has one.
func Register(c *Cipher) { schema.RegisterSerializer("accesscode", serializer{c}) }

type serializer struct{ c *Cipher }

func (s serializer) Scan(ctx context.Context, field *schema.Field, dst reflect.Value, dbValue interface{}) error {
	var stored string
	switch v := dbValue.(type) {
	case nil:
	case string:
		stored = v
	case []byte:
		stored = string(v)
	default:
		return fmt.Errorf("access code column holds %T", dbValue)
	}
	code, err := s.c.Open(stored)
	if err != nil {
		// One damaged row must not break a whole device list. It reads as
		// "no code", which never verifies.
		log.Printf("[access-code] %s.%s: %v", field.Schema.Table, field.DBName, err)
		code = ""
	}
	field.ReflectValueOf(ctx, dst).SetString(code)
	return nil
}

func (s serializer) Value(_ context.Context, _ *schema.Field, _ reflect.Value, fieldValue interface{}) (interface{}, error) {
	code, ok := fieldValue.(string)
	if !ok {
		return nil, fmt.Errorf("access code field holds %T", fieldValue)
	}
	return s.c.Seal(code)
}
