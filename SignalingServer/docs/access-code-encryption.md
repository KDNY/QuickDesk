# Access codes are encrypted in the database

`devices.access_code` and `user_favorites.access_password` are stored as
`enc:v1:<base64>` (AES-256-GCM). The key is `ACCESS_CODE_KEY` in the server's
`.env`; it is never written to the database. Clients see no difference.

This protects a copied database or backup. It does not protect against someone
who controls the running server, because an owner's apps read the code back for
one-click connect.

The server does not start when the key is missing or wrong, or when the columns
are still too short. In each case the database is left unchanged.

`business_keys.secret` holds each business key the same way, so a super admin
can show its QR code or email it again (each time is written to the audit log).
Requests are still checked against the hash. A key made before this column
existed is filled in the first time a device uses it. Add the column before
starting the new image; an older server ignores it:

```sql
ALTER TABLE business_keys ADD COLUMN IF NOT EXISTS secret TEXT NOT NULL DEFAULT '';
```

## Update an existing server

1. Back up the database. This backup still contains readable codes: delete it
   once the update has proved itself.
2. Make the key with `openssl rand -base64 32` and add it to `.env` as
   `ACCESS_CODE_KEY=`. Keep a copy of the key outside the database backups.
3. Apply `migrations/001_init.sql`, or only these two statements. The old
   server then logs a few `cached plan must not change result type` errors and
   devices reconnect, so continue with step 4 straight away.

   ```sql
   ALTER TABLE devices ALTER COLUMN access_code TYPE TEXT;
   ALTER TABLE user_favorites ALTER COLUMN access_password TYPE TEXT;
   ```

4. Start the new image. It encrypts the stored codes once and logs
   `Access codes are encrypted at rest (N converted now).`
5. Check, expecting 0 from both:

   ```sql
   SELECT count(*) FROM devices WHERE access_code <> '' AND access_code NOT LIKE 'enc:v1:%';
   SELECT count(*) FROM user_favorites WHERE access_password <> '' AND access_password NOT LIKE 'enc:v1:%';
   ```

6. Remove the old values from the table files:
   `VACUUM FULL devices;` and `VACUUM FULL user_favorites;`
7. Refresh the access code on every device. Copies of the old codes remain in
   earlier backups and in old app logs; a new code makes them useless.

## Roll back

An older server would treat the encrypted text as the code, so decrypt first:

```bash
docker exec -w /opt/quickdesk -e LOG_DIR=/data/logs <container> ./signaling -decrypt-access-codes
```

Then start the older image straight away. The wider columns can stay.

## Lost key

Clear the codes, set a new key and start the server. Each device reports its
code again when its app restarts or its code changes; saved codes in favorites
have to be typed again.

```sql
UPDATE devices SET access_code = '';
UPDATE business_keys SET secret = '';  -- filled in again on the next use
UPDATE user_favorites SET access_password = '';
```
