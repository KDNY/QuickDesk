package service

import (
	"context"
	"errors"
	"testing"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

func uidPtr(v uint) *uint { return &v }

// Binding exposes the access code and code-free control, so only the current
// owner may re-bind without proof (device-claim hole, 2026-12-17).
func TestCheckBindProof(t *testing.T) {
	cases := []struct {
		name string
		dev  models.Device
		user uint
		code string
		want error
	}{
		{"owner rebinds without code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 1, "", nil},
		{"unbound device, no code", models.Device{AccessCode: "123456"}, 2, "", ErrBindProofRequired},
		{"unbound device, right code", models.Device{AccessCode: "123456"}, 2, "123456", nil},
		{"unbound device, wrong code", models.Device{AccessCode: "123456"}, 2, "654321", ErrBindProofInvalid},
		{"takeover, no code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "", ErrBindProofRequired},
		{"takeover, wrong code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "12345", ErrBindProofInvalid},
		{"takeover, right code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "123456", nil},
		{"device never set a code", models.Device{}, 2, "anything", ErrBindProofInvalid},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			d := tc.dev
			if got := CheckBindProof(&d, tc.user, tc.code); !errors.Is(got, tc.want) {
				t.Fatalf("CheckBindProof() = %v, want %v", got, tc.want)
			}
		})
	}
}

// keep_owner: a free device is bound, one that another account has stays there.
func TestKeepOwnerNeverTakesADeviceOver(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	devices := NewDeviceService(repository.NewDeviceRepository(db), NewDeviceSecretService())
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid) VALUES ('100000001', 'uuid-1')`).Error)
	must(t, devices.SetAccessCode(ctx, "100000001", "123456"))

	if _, err := devices.BindToUser(ctx, 1, "100000001", 1, "123456", true); err != nil {
		t.Fatalf("free device: %v", err)
	}
	if r, err := devices.BindToUser(ctx, 1, "100000001", 1, "", true); err != nil || !r.AlreadyOwned {
		t.Fatalf("own device: %+v, %v", r, err)
	}
	if _, err := devices.BindToUser(ctx, 1, "100000001", 2, "654321", true); !errors.Is(err, ErrBindProofInvalid) {
		t.Fatalf("wrong code: %v", err)
	}
	if _, err := devices.BindToUser(ctx, 1, "100000001", 2, "123456", true); !errors.Is(err, ErrBindHasOwner) {
		t.Fatalf("another account's device: %v", err)
	}
	if r, err := devices.BindToUser(ctx, 1, "100000001", 2, "123456", false); err != nil || r.PreviousOwner == nil {
		t.Fatalf("take-over without keep_owner: %+v, %v", r, err)
	}
}
