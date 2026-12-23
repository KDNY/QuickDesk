package service

import (
	"context"
	"encoding/base64"
	"errors"
	"os"
	"strings"
	"testing"

	"quickdesk/signaling/internal/accesscode"
	"quickdesk/signaling/internal/repository"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

// Needs an empty PostgreSQL database:
//
//	TEST_DATABASE_URL="host=127.0.0.1 port=5432 user=... dbname=..." go test ./internal/service
//
// It applies migrations/001_init.sql and works inside its own schema.
func storageDB(t *testing.T) (*gorm.DB, *accesscode.Cipher) {
	t.Helper()
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("TEST_DATABASE_URL is not set")
	}
	c, err := accesscode.NewCipher(base64.StdEncoding.EncodeToString([]byte(strings.Repeat("k", 32))))
	if err != nil {
		t.Fatal(err)
	}
	accesscode.Register(c)

	const schema = "access_code_storage_test"
	root, err := gorm.Open(postgres.Open(dsn), &gorm.Config{})
	if err != nil {
		t.Fatal(err)
	}
	drop := func() { root.Exec("DROP SCHEMA IF EXISTS " + schema + " CASCADE") }
	drop()
	t.Cleanup(func() { drop(); closeDB(root) })
	must(t, root.Exec("CREATE SCHEMA "+schema).Error)
	db, err := gorm.Open(postgres.Open(dsn+" search_path="+schema), &gorm.Config{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { closeDB(db) })
	ddl, err := os.ReadFile("../../migrations/001_init.sql")
	must(t, err)
	must(t, db.Exec(string(ddl)).Error)
	must(t, db.Exec(`INSERT INTO users (username, password) VALUES ('u1', 'x'), ('u2', 'x')`).Error)
	return db, c
}

// closeDB gives its connections back: the database has room for only so many.
func closeDB(db *gorm.DB) {
	if pool, err := db.DB(); err == nil {
		_ = pool.Close()
	}
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func raw(t *testing.T, db *gorm.DB, query string) string {
	t.Helper()
	var v string
	must(t, db.Raw(query).Scan(&v).Error)
	return v
}

func wantSealed(t *testing.T, stored, code string) {
	t.Helper()
	if !strings.HasPrefix(stored, "enc:v1:") || strings.Contains(stored, code) {
		t.Fatalf("stored in plain text: %q", stored)
	}
}

const (
	storedCode     = "SELECT access_code FROM devices WHERE device_id = '100000001'"
	storedFavorite = "SELECT access_password FROM user_favorites WHERE device_id = '100000001'"
)

func TestAccessCodesAreEncryptedAtRest(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	repo := repository.NewDeviceRepository(db)
	devices := NewDeviceService(repo, NewDeviceSecretService())
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid) VALUES ('100000001', 'uuid-1')`).Error)

	// Verify.
	must(t, devices.SetAccessCode(ctx, "100000001", "123456"))
	wantSealed(t, raw(t, db, storedCode), "123456")
	for code, want := range map[string]bool{"123456": true, "654321": false, "": false, raw(t, db, storedCode): false} {
		if _, ok, err := devices.VerifyAccessCode(ctx, "100000001", code); err != nil || ok != want {
			t.Fatalf("VerifyAccessCode(%q) = %v, %v", code, ok, err)
		}
	}

	// Bind: still needs the right code, and saving the row keeps it encrypted.
	if _, err := devices.BindToUser(ctx, 1, "100000001", 1, "654321", false); !errors.Is(err, ErrBindProofInvalid) {
		t.Fatalf("bind with wrong code: %v", err)
	}
	_, err := devices.BindToUser(ctx, 1, "100000001", 1, "123456", false)
	must(t, err)
	wantSealed(t, raw(t, db, storedCode), "123456")
	d, err := repo.GetByDeviceID(ctx, "100000001")
	must(t, err)
	if d.AccessCode != "123456" {
		t.Fatalf("owner reads %q", d.AccessCode)
	}

	// Favorites.
	favorites := NewFavoriteService(db)
	fav, err := favorites.Add(ctx, 1, 2, FavoriteInput{DeviceID: "100000001", AccessPassword: "123456"})
	must(t, err)
	if fav.AccessPassword != "123456" {
		t.Fatalf("Add returned %q", fav.AccessPassword)
	}
	wantSealed(t, raw(t, db, storedFavorite), "123456")
	next := "777777"
	_, err = favorites.Update(ctx, 2, "100000001", FavoritePatch{AccessPassword: &next})
	must(t, err)
	wantSealed(t, raw(t, db, storedFavorite), next)
	list, err := favorites.List(ctx, 2)
	must(t, err)
	if len(list) != 1 || list[0].AccessPassword != next {
		t.Fatalf("List = %+v", list)
	}
}

func TestStoredCodesConvertBothWays(t *testing.T) {
	db, c := storageDB(t)
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid, access_code) VALUES
		('100000001', 'uuid-1', '123456'), ('100000002', 'uuid-2', ''), ('100000003', 'uuid-3', NULL)`).Error)
	must(t, db.Exec(`INSERT INTO user_favorites (user_id, device_id, access_password) VALUES (1, '100000001', '222222')`).Error)

	// Old rows still work before they are converted.
	devices := NewDeviceService(repository.NewDeviceRepository(db), NewDeviceSecretService())
	if _, ok, err := devices.VerifyAccessCode(context.Background(), "100000001", "123456"); err != nil || !ok {
		t.Fatalf("plain row: %v, %v", ok, err)
	}
	if _, ok, err := devices.VerifyAccessCode(context.Background(), "100000003", ""); err != nil || ok {
		t.Fatalf("NULL row: %v, %v", ok, err)
	}

	for _, want := range []int{2, 0} { // a second start changes nothing
		if n, err := accesscode.EncryptStored(db, c); err != nil || n != want {
			t.Fatalf("EncryptStored = %d, %v; want %d", n, err, want)
		}
	}
	wantSealed(t, raw(t, db, storedCode), "123456")
	wantSealed(t, raw(t, db, storedFavorite), "222222")

	// The wrong key stops the server and leaves the rows alone.
	other, err := accesscode.NewCipher(base64.StdEncoding.EncodeToString([]byte(strings.Repeat("z", 32))))
	must(t, err)
	before := raw(t, db, storedCode)
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid, access_code) VALUES ('100000004', 'uuid-4', '444444')`).Error)
	if _, err := accesscode.EncryptStored(db, other); err == nil {
		t.Fatal("accepted the wrong key")
	}
	if raw(t, db, storedCode) != before || raw(t, db, "SELECT access_code FROM devices WHERE device_id = '100000004'") != "444444" {
		t.Fatal("a failed start changed stored codes")
	}

	if n, err := accesscode.DecryptStored(db, c); err != nil || n != 2 {
		t.Fatalf("DecryptStored = %d, %v", n, err)
	}
	if raw(t, db, storedCode) != "123456" || raw(t, db, storedFavorite) != "222222" {
		t.Fatal("rollback did not restore the codes")
	}
}
