package accesscode

import (
	"fmt"

	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

var storedColumns = []struct{ table, column string }{
	{"devices", "access_code"},
	{"user_favorites", "access_password"},
}

// EncryptStored encrypts every code still stored in plain text and returns how
// many it changed. It also proves the key opens the codes that are already
// encrypted, so a wrong key stops the server instead of losing codes. All or
// nothing: on any error the database is left as it was.
func EncryptStored(db *gorm.DB, c *Cipher) (int, error) {
	return rewriteStored(db, func(stored string) (string, error) {
		if isSealed(stored) {
			_, err := c.Open(stored)
			return stored, err
		}
		return c.Seal(stored)
	})
}

// DecryptStored puts the codes back to plain text. Only for rolling back to a
// server version that cannot read encrypted codes.
func DecryptStored(db *gorm.DB, c *Cipher) (int, error) {
	return rewriteStored(db, c.Open)
}

func rewriteStored(db *gorm.DB, convert func(string) (string, error)) (int, error) {
	changed := 0
	// Logging is off because GORM prints a slow or failed statement with its
	// values.
	err := db.Session(&gorm.Session{Logger: logger.Discard}).Transaction(func(tx *gorm.DB) error {
		for _, col := range storedColumns {
			var rows []struct {
				ID     uint
				Stored string
			}
			if err := tx.Raw(fmt.Sprintf("SELECT id, %[2]s AS stored FROM %[1]s WHERE %[2]s <> '' ORDER BY id FOR UPDATE",
				col.table, col.column)).Scan(&rows).Error; err != nil {
				return fmt.Errorf("read %s.%s: %w", col.table, col.column, err)
			}
			for _, row := range rows {
				next, err := convert(row.Stored)
				if err != nil {
					return fmt.Errorf("%s.%s id=%d: %w", col.table, col.column, row.ID, err)
				}
				if next == row.Stored {
					continue
				}
				if err := tx.Exec(fmt.Sprintf("UPDATE %s SET %s = ? WHERE id = ?", col.table, col.column),
					next, row.ID).Error; err != nil {
					return fmt.Errorf("write %s.%s id=%d: %w", col.table, col.column, row.ID, err)
				}
				changed++
			}
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	return changed, nil
}
