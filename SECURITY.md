# Security

## Reporting a vulnerability

Please do not open a public issue. Use **Security > Report a vulnerability** in
[this repository](https://github.com/kamszulc/helio-monitor/security), which stays private. Say what is affected, how to repeat
it and what somebody could do with it. This is a spare-time project, so there is no promised response time. Only the newest
version on `main` gets fixes.

## The strap's auth key is a secret

The key is 32 characters, digits and letters a to f. Whoever has it and is near your strap can connect to it and read your health
data.

- Never put it in an issue, a log, a screenshot or a commit.
- In the app it is stored in the iPhone's keychain, for that device only, and it is not in
  the CSV export.
- The Mac tool reads it from `~/.config/helio-monitor/auth_key` and refuses a file that other users can open.
- `scripts/verify.sh` fails when it finds something that looks like a key in the repository.

**If your key got out,** pair the strap again in Zepp. That creates a new key, and the old one stops working. Then enter the new one in
the app under Strap.

Nobody from this project will ask for your key or your Zepp password.

## Also private

CSV exports, `helio-probe` dumps and Zepp exports are health data. Do not attach them to issues. A few made-up rows in the same
format are enough.
