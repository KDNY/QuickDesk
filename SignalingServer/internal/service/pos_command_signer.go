package service

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
	"time"
)

const (
	posRequestVersion = 1
	// The tablet refuses a request that is valid for longer.
	posRequestLife = 10 * time.Minute
	// How wrong the tablet's clock may be.
	posClockError = 2 * time.Minute
	// The tablet refuses a longer request.
	posRequestMax = 128 * 1024
)

var (
	errPosKey   = errors.New("must be a P-256 private key: DER in base64")
	errPosKeyID = errors.New("must be 1 to 32 letters, digits, dots, dashes or underscores")
	posKeyID    = regexp.MustCompile(`^[A-Za-z0-9._-]{1,32}$`)
)

// PosCommandSigner signs the requests a tablet accepts. The private key exists
// only on this server; every DialPOS build holds the public half.
type PosCommandSigner struct {
	keyID string
	key   *ecdsa.PrivateKey
}

// NewPosCommandSigner returns nil without a key: commands are off.
func NewPosCommandSigner(keyID, key string) (*PosCommandSigner, error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return nil, nil
	}
	if !posKeyID.MatchString(keyID) {
		return nil, errPosKeyID
	}
	// The errors below never carry the parser's text: it could quote the key.
	der, err := base64.StdEncoding.DecodeString(key)
	if err != nil {
		return nil, errPosKey
	}
	parsed, err := x509.ParsePKCS8PrivateKey(der)
	if err != nil { // openssl genpkey -outform DER writes the older SEC 1 form
		parsed, err = x509.ParseECPrivateKey(der)
	}
	if err != nil {
		return nil, errPosKey
	}
	ec, ok := parsed.(*ecdsa.PrivateKey)
	if !ok || ec.Curve != elliptic.P256() {
		return nil, errPosKey
	}
	return &PosCommandSigner{keyID: keyID, key: ec}, nil
}

// PublicKey is what goes into the DialPOS build (support.command.keys). It is
// not a secret.
func (s *PosCommandSigner) PublicKey() (string, error) {
	der, err := x509.MarshalPKIXPublicKey(&s.key.PublicKey)
	if err != nil {
		return "", err
	}
	return s.keyID + "=" + base64.StdEncoding.EncodeToString(der), nil
}

// posRequest is what a tablet is asked to do.
type posRequest struct {
	Version     int    `json:"version"`
	Request     string `json:"request"` // run, dry_run, status, cancel, stop, list_commands
	DeviceID    string `json:"device_id"`
	IssuedAt    int64  `json:"issued_at"`
	ExpiresAt   int64  `json:"expires_at"`
	RequestedBy string `json:"requested_by"`
	Agent       string `json:"agent,omitempty"`
	Command     string `json:"command,omitempty"`    // run, dry_run
	CommandID   string `json:"command_id,omitempty"` // status, cancel
}

func (s *PosCommandSigner) sign(r posRequest) (string, error) {
	r.Version = posRequestVersion
	payload, err := json.Marshal(r)
	if err != nil {
		return "", err
	}
	hash := sha256.Sum256(payload)
	signature, err := ecdsa.SignASN1(rand.Reader, s.key, hash[:])
	if err != nil {
		return "", err
	}
	body, err := json.Marshal(map[string]string{
		"key_id":    s.keyID,
		"payload":   base64.StdEncoding.EncodeToString(payload),
		"signature": base64.StdEncoding.EncodeToString(signature),
	})
	return string(body), err
}
