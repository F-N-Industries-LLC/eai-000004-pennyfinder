# Notes for App Review (draft)

No account or sign-in is needed.

How to try the app:
1. Open the Stores tab. Allow location to find nearby stores, or search by ZIP code (for example 76137) and choose a Home Depot and a Lowe's.
2. Deals tab: switch between "Reported pennies" and "Clearance" for Home Depot. Use the filter chips and the sort menu.
3. Scan tab, "Clearance tag": photograph any retail shelf tag, or choose a photo. The tag is read on the device. "Barcode" mode scans a package UPC or accepts a typed SKU (for example 1006605421).
4. Open any item and track it. The Tracker tab keeps its price history, scanned tags and the register log.

If the retailers' sites ask your network for a human check, the app says so and stops reading that site; this is expected. To see every screen without the sites, turn on Stores > Sample data > "Show sample data". It fills each tab with invented items and reads nothing from the network while on.

Where the information comes from: the app opens public pages of homedepot.com, lowes.com and pennycentral.com in a web view on the device, as a browser would, and displays what those pages show, labeled with its source and age. It does not sign in to any service. Pages are read one at a time at a person's pace, and the app never retries past a human check. CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral; the description says so.

The AI assistant (Deals > "Ask AI") is optional. Without a key, and always in sample-data mode, it ranks the store's items on the device and sends nothing. If a user adds their own Anthropic API key (Stores > AI assistant), a request and the item details the app holds for that store are sent to Anthropic's API under the user's account, only when the user asks; the key is kept in the Keychain. No key is needed to review the app: turn on sample data, open Deals > "Ask AI" and tap "Make my list".

The Learn tab is the app's own written guide.
