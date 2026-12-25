# ttrek-web-address-book

Mount with `ttrek-web-user` to give members a private address book. The default prefix is `/addresses`. Members can add, edit and remove entries and choose separate shipping and billing defaults. Each address has its own ID and revision. Members can edit different addresses independently.

## Address fields

Set these booleans in the address-book mount’s `settings` object in `app.json`. Both the personal editor and the embedded picker use them. Existing saved addresses keep their recorded details when edited with a field disabled.

| Setting | Default | Field |
| --- | --- | --- |
| `show_organization` | false | Optional organization |
| `show_additional_address_lines` | false | Optional extra address lines |
| `show_contact_phone` | true | Required international contact phone |

For example, this mount collects extra address lines and skips the phone field.

```json
{"package":"ttrek-web-address-book","id":"address_book","prefix":"/addresses","settings":{"show_additional_address_lines":true,"show_contact_phone":false}}
```

The country field in both views uses the `ui-blocks` combobox. Type part of a country name or its two-letter code, then choose a match. Both views submit the same code when JavaScript is disabled.

Country codes come from the bundled countries reference pack (IANA tzdb 2026f). Phone numbers accept spaces, hyphens, parentheses and periods. The canonical form begins with + and contains at most 15 digits, a recognized calling code and subscriber digits. The bundled calling_codes pack comes from libphonenumber 8.13.51. Shared calling codes and phones from other countries are supported. This check does not verify reachability or national numbering plans. Reference licenses are under data/.

The mount exports `address_book/picker`, `address_book/list` and `address_book/editor` for signed-in members. See the [widget examples and command reference](https://github.com/jerily/ttrek.ai/blob/main/docs/address-book.md).

## Storage and provisioning

Install with `make install PREFIX=/path/to/runtime`. Native hosts call `::ttrek::web::address_book::initdb $db` during provisioning and mount the package with the authenticated user service. Checkout integrates with payments through the host's optional billing-address callback.

`web_addresses` has one row per address, keyed by `(tenant, user_id, id)`. The public account ID is the `user_id`. The account store encrypts `name`, `organization`, `line1`, `line2`, `phone` and `label` separately, binding each value to its tenant, user, address and field. Country, state, city, postal code, roles and metadata remain readable in SQL. Timestamps are Unix microseconds.

The schema indexes shipping and billing eligibility per member and geographic searches by tenant, country and either state/city or postal code. For example, a member’s shipping addresses can be queried directly.

```sql
SELECT id, revision, city, state, postal_code, country
FROM web_addresses
WHERE tenant = :tenant AND user_id = :user_id AND shipping = 1;
```

A unique internal slot between 1 and 50 enforces the per-member limit. `web_address_defaults` stores at most one address per tenant, user and role. A composite foreign key ensures the address belongs to the same member and clears defaults on deletion. Removing a role clears the corresponding default in the edit transaction.

**Existing generated apps require manual migration.** Provisioning creates the new tables. It leaves any old `web_address_books` table untouched. The package does not read or convert old books.

## Browser assets

The `cdn.files` list in [app.json](app.json) registers the browser files under `assets/`. The host supplies the package URLs in `ttrek_cdn`. Standalone templates retain the original local routes. Register new imports and stylesheets with their sibling files and release a new package version when the bytes change.
