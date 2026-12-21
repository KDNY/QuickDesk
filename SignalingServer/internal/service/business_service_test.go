package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"gorm.io/gorm"
)

func newBusinesses(t *testing.T, db *gorm.DB, legacyKey string) *BusinessService {
	t.Helper()
	s, err := NewBusinessService(db, NewSessionRecordingService(db), legacyKey)
	must(t, err)
	return s
}

func wantErr(t *testing.T, what string, got, want error) {
	t.Helper()
	if !errors.Is(got, want) {
		t.Fatalf("%s: got %v, want %v", what, got, want)
	}
}

func count(t *testing.T, db *gorm.DB, table string) int64 {
	t.Helper()
	var n int64
	must(t, db.Table(table).Count(&n).Error)
	return n
}

func TestExistingKeyBecomesHomeKeyOnce(t *testing.T) {
	db, _ := storageDB(t)
	home, err := newBusinesses(t, db, "old-key").ByKey("old-key")
	must(t, err)
	if home.ID != models.HomeBusinessID || home.Name != "DialPOS" || !home.RemoteControl {
		t.Fatalf("home = %+v", home)
	}

	// A restart adds nothing, and a home key that was turned off stays off.
	must(t, db.Exec(`UPDATE business_keys SET status = FALSE`).Error)
	_, err = newBusinesses(t, db, "old-key").ByKey("old-key")
	wantErr(t, "key turned off", err, ErrKeyOff)
	if n := count(t, db, "business_keys"); n != 1 {
		t.Fatalf("%d keys", n)
	}
}

func TestNoKeyMeansNobodyGetsIn(t *testing.T) {
	db, _ := storageDB(t)
	s := newBusinesses(t, db, "")
	for _, key := range []string{"", "x"} {
		_, err := s.ByKey(key)
		wantErr(t, fmt.Sprintf("key %q", key), err, ErrKeyInvalid)
	}
}

// Keys from before they were kept can be shown again once a device used them.
func TestKeyCanBeShownAgain(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "old-key-of-the-first-server")
	form := NewBusinessForm()
	form.Name = "Other"
	b, key, err := s.Create(ctx, form)
	must(t, err)
	keys, err := s.Keys(ctx, b.ID)
	must(t, err)
	shown, err := s.RevealKey(ctx, b.ID, keys[0].ID)
	must(t, err)
	if shown != key || !keys[0].CanShow {
		t.Fatalf("shown %q, row %+v", shown, keys[0])
	}
	var stored string
	must(t, db.Raw(`SELECT secret FROM business_keys WHERE id = ?`, keys[0].ID).Scan(&stored).Error)
	if !strings.HasPrefix(stored, "enc:v1:") || strings.Contains(stored, key) {
		t.Fatalf("key is not encrypted: %q", stored)
	}
	_, err = s.RevealKey(ctx, models.HomeBusinessID, keys[0].ID)
	wantErr(t, "through another business", err, gorm.ErrRecordNotFound)

	must(t, db.Exec(`UPDATE business_keys SET secret = ''`).Error)
	s = newBusinesses(t, db, "")
	_, err = s.RevealKey(ctx, b.ID, keys[0].ID)
	wantErr(t, "not used yet", err, ErrKeyNotKept)
	_, err = s.ByKey(key)
	must(t, err)
	for end := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if shown, err = s.RevealKey(ctx, b.ID, keys[0].ID); err == nil || time.Now().After(end) {
			break
		}
	}
	must(t, err)
	if shown != key {
		t.Fatalf("shown after use %q", shown)
	}

	off := false
	_, err = s.UpdateKey(ctx, b.ID, keys[0].ID, nil, &off)
	must(t, err)
	_, err = s.RevealKey(ctx, b.ID, keys[0].ID)
	wantErr(t, "off", err, ErrKeyOff)
}

func TestDeleteKey(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "old-key-of-the-first-server")
	keys, err := s.Keys(ctx, models.HomeBusinessID)
	must(t, err)
	first := keys[0].ID
	off := false
	_, err = s.DeleteKey(ctx, models.HomeBusinessID, first)
	wantErr(t, "on", err, ErrKeyIsOn)
	_, err = s.UpdateKey(ctx, models.HomeBusinessID, first, nil, &off)
	must(t, err)
	_, err = s.DeleteKey(ctx, models.HomeBusinessID, first)
	wantErr(t, "only key", err, ErrLastKey)

	_, second, err := s.CreateKey(ctx, models.HomeBusinessID, "New")
	must(t, err)
	_, err = s.DeleteKey(ctx, 999, first)
	wantErr(t, "no such business", err, ErrBusinessNotFound)
	_, err = s.DeleteKey(ctx, models.HomeBusinessID, first)
	must(t, err)
	_, err = s.ByKey("old-key-of-the-first-server")
	wantErr(t, "deleted key", err, ErrKeyInvalid)
	// It must not come back at the next start.
	s = newBusinesses(t, db, "old-key-of-the-first-server")
	_, err = s.ByKey("old-key-of-the-first-server")
	wantErr(t, "deleted key after a restart", err, ErrKeyInvalid)
	_, err = s.ByKey(second)
	must(t, err)
	_, err = s.DeleteKey(ctx, models.HomeBusinessID, first)
	wantErr(t, "deleted twice", err, gorm.ErrRecordNotFound)
}

func TestBusinessKeysAndSwitches(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "home-key")

	form := NewBusinessForm()
	form.Name, form.FileTransfer, form.AITools = "Other", false, false
	b, key, err := s.Create(ctx, form)
	must(t, err)
	if b.ID == models.HomeBusinessID {
		t.Fatal("new business took the home id")
	}
	got, err := s.ByKey(key)
	must(t, err)
	// Switches that are off must really be stored as off.
	if got.ID != b.ID || got.FileTransfer || got.AITools || !got.Clipboard || !got.AllowSupport || got.WebAccess {
		t.Fatalf("by key = %+v", got)
	}
	var stored string
	must(t, db.Raw(`SELECT key_hash || label || last4 FROM business_keys WHERE business_id = ?`, b.ID).Scan(&stored).Error)
	if stored != hashKey(key)+"First key"+key[len(key)-4:] {
		t.Fatalf("stored %q", stored)
	}

	// A second key works on its own.
	row, second, err := s.CreateKey(ctx, b.ID, "Tills")
	must(t, err)
	off := false
	_, err = s.UpdateKey(ctx, b.ID, row.ID, nil, &off)
	must(t, err)
	_, err = s.ByKey(second)
	wantErr(t, "second key off", err, ErrKeyOff)
	_, err = s.ByKey(key)
	must(t, err)
	_, err = s.UpdateKey(ctx, models.HomeBusinessID, row.ID, nil, &off)
	wantErr(t, "key through another business", err, gorm.ErrRecordNotFound)
	_, _, err = s.CreateKey(ctx, 999, "")
	wantErr(t, "key for no business", err, ErrBusinessNotFound)

	// Names and limits.
	form.Name = " other "
	_, _, err = s.Create(ctx, form)
	wantErr(t, "same name", err, ErrBusinessNameTaken)
	form.Name = "  "
	_, _, err = s.Create(ctx, form)
	wantErr(t, "no name", err, ErrBusinessNameEmpty)
	zero := 0
	form.Name, form.DeviceLimit = "Third", &zero
	_, _, err = s.Create(ctx, form)
	wantErr(t, "limit 0", err, ErrDeviceLimitValue)

	// Off: refused at once; on again: works again.
	form = FormOf(got)
	form.Status = false
	_, err = s.Update(ctx, b.ID, form)
	must(t, err)
	_, err = s.ByKey(key)
	wantErr(t, "business off", err, ErrBusinessOff)
	form.Status = true
	_, err = s.Update(ctx, b.ID, form)
	must(t, err)
	_, err = s.ByKey(key)
	must(t, err)

	// The home business can be renamed but not turned off.
	home, _ := s.Get(models.HomeBusinessID)
	form = FormOf(home)
	form.Name = "Support"
	_, err = s.Update(ctx, home.ID, form)
	must(t, err)
	form.Status = false
	_, err = s.Update(ctx, home.ID, form)
	wantErr(t, "home off", err, ErrBusinessIsHome)
}

func TestWhoCanConnect(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "home-key")
	home, _ := s.Get(models.HomeBusinessID)
	add := func(name string, support, on bool) models.Business {
		f := NewBusinessForm()
		f.Name, f.AllowSupport, f.Status = name, support, on
		b, _, err := s.Create(ctx, f)
		must(t, err)
		return b
	}
	open, closed, off := add("Open", true, true), add("Closed", false, true), add("Off", true, false)
	for _, tc := range []struct {
		from, to models.Business
		want     bool
	}{
		{home, home, true}, {home, open, true}, {home, closed, false}, {home, off, false},
		{open, open, true}, {open, home, false}, {open, closed, false}, {closed, closed, true},
		{models.Business{}, home, false},
	} {
		if target, ok := s.CanConnect(tc.from, tc.to.ID); ok != tc.want || (ok && target.ID != tc.to.ID) {
			t.Errorf("%q to %q = %v", tc.from.Name, tc.to.Name, ok)
		}
	}
	if _, ok := s.CanConnect(home, 999); ok {
		t.Error("connected to a business that does not exist")
	}
}

func TestBusinessesAreKeptApart(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "home-key")
	f := NewBusinessForm()
	two := 2
	f.Name, f.DeviceLimit = "Other", &two
	other, _, err := s.Create(ctx, f)
	must(t, err)

	repo := repository.NewDeviceRepository(db)
	devices := NewDeviceService(repo, NewDeviceSecretService())
	users := NewUserService(db, UserServiceDeps{DeviceUnbinder: repo})
	favorites := NewFavoriteService(db)

	// Accounts.
	u, err := users.Register(ctx, RegisterInput{BusinessID: other.ID, Username: "owner", Password: "password1", Phone: "13800000000"})
	must(t, err)
	_, err = users.Register(ctx, RegisterInput{Username: "nobody", Password: "password1"})
	wantErr(t, "account without a business", err, ErrBusinessNotFound)
	for _, id := range []string{"owner", "13800000000"} {
		_, err = users.LoginByIdentifier(ctx, other.ID, id, "password1")
		must(t, err)
		_, err = users.LoginByIdentifier(ctx, models.HomeBusinessID, id, "password1")
		wantErr(t, "sign in with another business's key", err, ErrBadCredentials)
	}
	_, err = users.LoginByPhone(ctx, models.HomeBusinessID, "13800000000")
	wantErr(t, "SMS sign in", err, ErrUserNotFound)
	wantErr(t, "password reset", users.ResetPasswordByPhone(ctx, models.HomeBusinessID, "13800000000", "password2"), ErrUserNotFound)

	// Devices.
	_, err = devices.Provision(ctx, ProvisionRequest{DeviceUUID: "x"})
	wantErr(t, "device without a business", err, ErrBusinessNotFound)
	first, err := devices.Provision(ctx, ProvisionRequest{BusinessID: other.ID, DeviceUUID: "a"})
	must(t, err)
	_, err = devices.Provision(ctx, ProvisionRequest{BusinessID: models.HomeBusinessID, DeviceUUID: "a"})
	wantErr(t, "same device, other key", err, ErrDeviceOtherBusiness)
	if _, ok, err := devices.VerifyDeviceSecret(ctx, first.DeviceID, first.DeviceSecret); err != nil || !ok {
		t.Fatalf("the refused provision changed the secret: %v %v", ok, err)
	}
	must(t, devices.SetAccessCode(ctx, first.DeviceID, "123456"))
	_, err = devices.BindToUser(ctx, models.HomeBusinessID, first.DeviceID, 1, "123456", false)
	wantErr(t, "bind another business's device", err, gorm.ErrRecordNotFound)
	_, err = devices.BindToUser(ctx, other.ID, first.DeviceID, u.ID, "123456", false)
	must(t, err)

	// Support (account 1, home business) keeps it in its list; the owner stays.
	save := func(businessID, userID uint, id, code string) error {
		_, err := favorites.SaveForSupport(ctx, businessID, userID, id, code)
		return err
	}
	wantErr(t, "save without a code", save(models.HomeBusinessID, 1, first.DeviceID, ""), ErrBindProofRequired)
	wantErr(t, "save with a wrong code", save(models.HomeBusinessID, 1, first.DeviceID, "000000"), ErrBindProofInvalid)
	// Databases made by AutoMigrate have no unique index: saving again must not
	// depend on it.
	must(t, db.Exec("ALTER TABLE user_favorites DROP CONSTRAINT uq_user_favorite").Error)
	must(t, save(models.HomeBusinessID, 1, first.DeviceID, "123456"))
	mine := "Till"
	_, _, _, err = devices.Rename(ctx, first.DeviceID, 1, RenameInput{StationName: &mine})
	must(t, err)
	must(t, save(models.HomeBusinessID, 1, first.DeviceID, "123456")) // again: the typed name stays
	supportSees := func(code string) {
		t.Helper()
		saved, err := favorites.List(ctx, 1)
		must(t, err)
		// The client list has it too, with a code it can connect with.
		devs, err := favorites.SupportedDevices(ctx, 1)
		must(t, err)
		if code == "" {
			if len(devs) != 0 {
				t.Fatalf("support's client list with support off: %+v", devs)
			}
		} else if len(devs) != 1 || devs[0].DeviceID != first.DeviceID || devs[0].AccessCode != code || !devs[0].LoggedIn {
			t.Fatalf("support's client list, want code %q: %+v", code, devs)
		}
		if len(saved) != 1 || saved[0].AccessPassword != code || saved[0].RestaurantName != "Other" || saved[0].StationName != "Till" {
			t.Fatalf("support's list, want code %q: %+v", code, saved)
		}
	}
	supportSees("123456")
	must(t, devices.SetAccessCode(ctx, first.DeviceID, "654321"))
	supportSees("654321") // the device's current code
	if ids, err := favorites.SupportAccounts(ctx, first.DeviceID); err != nil || fmt.Sprint(ids) != "[1]" {
		t.Fatalf("support accounts: %v %v", ids, err)
	}
	_, err = favorites.Add(ctx, other.ID, u.ID, FavoriteInput{DeviceID: first.DeviceID})
	must(t, err)
	if list, err := favorites.List(ctx, u.ID); err != nil || len(list) != 1 || list[0].AccessPassword != "" {
		t.Fatalf("a favorite without proof shows a code: %+v %v", list, err)
	}
	if devs, err := favorites.SupportedDevices(ctx, u.ID); err != nil || len(devs) != 0 {
		t.Fatalf("a favorite without proof is in the client list: %+v %v", devs, err)
	}
	must(t, favorites.Delete(ctx, u.ID, first.DeviceID))
	if d, err := repo.GetByDeviceID(ctx, first.DeviceID); err != nil || d.UserID == nil || *d.UserID != u.ID || d.BusinessID != other.ID {
		t.Fatalf("the owner changed: %+v %v", d, err)
	}

	// Never the other way round, and not without the business's permission.
	home, err := devices.Provision(ctx, ProvisionRequest{BusinessID: models.HomeBusinessID, DeviceUUID: "home"})
	must(t, err)
	must(t, devices.SetAccessCode(ctx, home.DeviceID, "123456"))
	wantErr(t, "business saves a home device", save(other.ID, u.ID, home.DeviceID, "123456"), gorm.ErrRecordNotFound)
	_, err = favorites.Add(ctx, other.ID, u.ID, FavoriteInput{DeviceID: home.DeviceID})
	wantErr(t, "business favorites a home device", err, gorm.ErrRecordNotFound)
	must(t, db.Exec("UPDATE businesses SET allow_support = false WHERE id = ?", other.ID).Error)
	supportSees("")
	wantErr(t, "save with support off", save(models.HomeBusinessID, 1, first.DeviceID, "654321"), gorm.ErrRecordNotFound)
	must(t, db.Exec("UPDATE businesses SET allow_support = true WHERE id = ?", other.ID).Error)
	_, err = favorites.Add(ctx, models.HomeBusinessID, 1, FavoriteInput{DeviceID: first.DeviceID})
	wantErr(t, "favorite another business's device without proof", err, gorm.ErrRecordNotFound)
	_, err = favorites.Add(ctx, other.ID, u.ID, FavoriteInput{DeviceID: first.DeviceID})
	must(t, err)

	// Limit 2, one used: of five new devices at the same moment, one fits.
	var wg sync.WaitGroup
	errs := make([]error, 5)
	for i := range errs {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, errs[i] = devices.Provision(ctx, ProvisionRequest{BusinessID: other.ID, DeviceUUID: fmt.Sprintf("new-%d", i)})
		}()
	}
	wg.Wait()
	added := 0
	for _, err := range errs {
		if err == nil {
			added++
		} else {
			wantErr(t, "over the limit", err, ErrDeviceLimitReached)
		}
	}
	if added != 1 {
		t.Fatalf("%d devices added", added)
	}
	_, err = devices.Provision(ctx, ProvisionRequest{BusinessID: other.ID, DeviceUUID: "a"})
	must(t, err) // a device that is already in counts once

	// Moving takes the owner, names and favorites away.
	prev, moved, err := devices.MoveToBusiness(ctx, first.DeviceID, models.HomeBusinessID)
	must(t, err)
	if !moved || prev == nil || *prev != u.ID {
		t.Fatalf("moved=%v prev=%v", moved, prev)
	}
	if n := count(t, db, "user_devices") + count(t, db, "user_favorites"); n != 0 {
		t.Fatalf("%d rows left in the old business", n)
	}
	_, moved, err = devices.MoveToBusiness(ctx, first.DeviceID, models.HomeBusinessID)
	must(t, err)
	if moved {
		t.Fatal("moved twice")
	}
	_, _, err = devices.MoveToBusiness(ctx, first.DeviceID, 999)
	wantErr(t, "move to no business", err, ErrBusinessNotFound)
	_, _, err = devices.MoveToBusiness(ctx, "000000000", models.HomeBusinessID)
	wantErr(t, "move no device", err, gorm.ErrRecordNotFound)
	must(t, db.Exec(`UPDATE businesses SET device_limit = 1 WHERE id = ?`, other.ID).Error)
	_, _, err = devices.MoveToBusiness(ctx, first.DeviceID, other.ID)
	wantErr(t, "move into a full business", err, ErrDeviceLimitReached)
}

func TestDeleteBusiness(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := newBusinesses(t, db, "home-key")
	f := NewBusinessForm()
	f.Name = "Other"
	other, key, err := s.Create(ctx, f)
	must(t, err)
	repo := repository.NewDeviceRepository(db)
	users := NewUserService(db, UserServiceDeps{DeviceUnbinder: repo})
	u, err := users.Register(ctx, RegisterInput{BusinessID: other.ID, Username: "owner", Password: "password1"})
	must(t, err)
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid, business_id, user_id) VALUES
		('100000001', 'home', 1, 1), ('200000002', 'other', ?, ?)`, other.ID, u.ID).Error)
	must(t, db.Exec(`INSERT INTO user_devices (user_id, device_id) VALUES (1, '100000001'), (?, '200000002')`, u.ID).Error)
	// The home business recorded and connected to the other business's device.
	must(t, db.Exec(`INSERT INTO connection_histories (user_id, device_id, status) VALUES (1, '100000001', 'success'), (1, '200000002', 'success')`).Error)
	must(t, db.Exec(`INSERT INTO session_recordings (user_id, device_id, status, started_at) VALUES (1, '100000001', 'completed', NOW()), (1, '200000002', 'completed', NOW())`).Error)

	wantErr(t, "home", s.Delete(ctx, models.HomeBusinessID, "DialPOS"), ErrBusinessIsHome)
	wantErr(t, "still on", s.Delete(ctx, other.ID, "Other"), ErrBusinessIsOn)
	f.Status = false
	_, err = s.Update(ctx, other.ID, f)
	must(t, err)
	wantErr(t, "wrong name", s.Delete(ctx, other.ID, "other"), ErrBusinessConfirm)
	must(t, s.Delete(ctx, other.ID, "Other"))
	wantErr(t, "deleted twice", s.Delete(ctx, other.ID, "Other"), ErrBusinessNotFound)
	_, err = s.ByKey(key)
	wantErr(t, "key of a deleted business", err, ErrKeyInvalid)
	_, err = s.ByKey("home-key")
	must(t, err)

	for table, want := range map[string]int64{
		"businesses": 1, "business_keys": 1, "users": 2, "devices": 1, "user_devices": 1,
		"connection_histories": 1, "session_recordings": 1,
	} {
		if n := count(t, db, table); n != want {
			t.Errorf("%s: %d rows, want %d", table, n, want)
		}
	}
	list, err := s.List(ctx)
	must(t, err)
	if len(list) != 1 || list[0].Devices != 1 || list[0].Accounts != 2 || list[0].Name != "DialPOS" || !list[0].RemoteControl {
		t.Fatalf("list = %+v", list)
	}
}

func TestOneSuperAdminAlwaysRemains(t *testing.T) {
	db, _ := storageDB(t)
	ctx := context.Background()
	s := NewAdminUserService(repository.NewAdminUserRepository(db))
	must(t, db.Exec(`INSERT INTO admin_users (username, password, role, status) VALUES
		('a', 'x', 'super_admin', TRUE), ('b', 'x', 'super_admin', TRUE), ('c', 'x', 'admin', TRUE)`).Error)
	id := func(name string) uint {
		u, err := s.GetAdminUserByUsername(ctx, name)
		must(t, err)
		return u.ID
	}
	a, b, c := id("a"), id("b"), id("c")
	off := false

	wantErr(t, "delete yourself", s.DeleteAdminUser(ctx, a, a), ErrAdminSelf)
	_, _, err := s.UpdateAdminUser(ctx, a, a, &models.UpdateAdminUserRequest{Status: &off})
	wantErr(t, "turn yourself off", err, ErrAdminSelf)
	_, _, err = s.UpdateAdminUser(ctx, a, a, &models.UpdateAdminUserRequest{Role: "admin"})
	wantErr(t, "downgrade yourself", err, ErrAdminSelf)
	_, changed, err := s.UpdateAdminUser(ctx, a, a, &models.UpdateAdminUserRequest{Password: "new-password"})
	must(t, err)
	if !changed {
		t.Fatal("own password not changed")
	}
	_, _, err = s.UpdateAdminUser(ctx, c, b, &models.UpdateAdminUserRequest{Status: &off})
	wantErr(t, "plain admin", err, ErrNotSuperAdmin)

	// Both turn each other off at the same moment: one wins.
	var wg sync.WaitGroup
	var errs [2]error
	for i, pair := range [][2]uint{{a, b}, {b, a}} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, _, errs[i] = s.UpdateAdminUser(ctx, pair[0], pair[1], &models.UpdateAdminUserRequest{Status: &off})
		}()
	}
	wg.Wait()
	if (errs[0] == nil) == (errs[1] == nil) {
		t.Fatalf("errors: %v, %v", errs[0], errs[1])
	}
}
