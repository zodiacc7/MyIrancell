# Irancell Data Tray

A small Windows tray icon that shows the remaining data of an Irancell prepaid account.

- Shows the remaining data (GB/MB) and days until expiry as a colored icon next to the clock.
- Refreshes every 15 minutes. Left-click or "Refresh now" updates immediately.
- Asks for phone number and password once, then stores them in **Windows Credential Manager** (not in a file).
- Renews the session with a refresh token, so you normally do not need to log in again.

> **Unofficial.** This uses the same API as the public [my-irancell-cli](https://github.com/erfanium/my-irancell-cli) project. Irancell may change or block it at any time. Use it at your own risk and only for your own account.

## Requirements

- Windows 10 or 11 (uses Windows PowerShell 5.1, which is built in)
- No extra software to install

## Usage

1. Download or clone this folder. Keep the files together.
2. Double-click `start.vbs`. The app starts with no console window.
3. On the first run, enter your phone number (starting with 98) and password.
4. Look for the colored icon next to the clock.

### Tray menu

- **Refresh now**: update immediately
- **Change login**: remove saved login and enter it again
- **Exit**: close the app

### Remove saved credentials

Close the app first (right-click the icon, then Exit), then run `Forget.bat`.

### Start with Windows (optional)

Create a shortcut to `start.vbs` and put it in the Startup folder (`Win+R`, type `shell:startup`).

## Files

| File | Purpose |
| --- | --- |
| `IrancellBalanceTray.ps1` | The whole application |
| `start.vbs` | Starts the app hidden |
| `Forget.bat` | Deletes saved credentials |

Runtime files created locally (`tray.log`) are ignored by git.

## Security notes

- Credentials are stored in Windows Credential Manager under the current Windows user. Anyone with access to your Windows account can read them.
- Never commit `tray.log` or any output file that contains account data.
- If you change your Irancell password, run `Change login` from the tray menu.

## Troubleshooting

Errors are written to `tray.log` in the same folder. The icon shows `?` when something fails.
