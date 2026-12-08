# Irancell remaining-data tray monitor (single file).
# Shows the remaining data of an Irancell prepaid account as a tray icon.
# Unofficial API for my.irancell.ir (based on the public my-irancell-cli code).
#
# Credentials are stored in Windows Credential Manager, never in plain text.
# The first run asks for phone number and password in a small window.
# Start with start.vbs (no window). Forget.bat (or -Forget) removes saved credentials.
# ASCII only on purpose, so the file works regardless of encoding.

param([switch]$Forget)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace IRCred {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct CREDENTIAL {
    public int Flags; public int Type; public string TargetName; public string Comment;
    public long LastWritten; public int CredentialBlobSize; public IntPtr CredentialBlob;
    public int Persist; public int AttributeCount; public IntPtr Attributes;
    public string TargetAlias; public string UserName;
  }
  public static class Native {
    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredWrite(ref CREDENTIAL cred, int flags);
    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredRead(string target, int type, int flags, out IntPtr cred);
    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredDelete(string target, int type, int flags);
    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool CredFree(IntPtr cred);
  }
  public static class NativeIcon {
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern bool DestroyIcon(IntPtr handle);
  }
}
"@

$ErrorActionPreference = 'Stop'
$script:Dir            = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:LogPath        = Join-Path $script:Dir 'tray.log'
$script:OldState       = Join-Path $script:Dir 'token-state.json'
$script:Inv            = [System.Globalization.CultureInfo]::InvariantCulture
$script:Base           = 'https://my.irancell.ir/api'
$script:BalanceMinutes = 15
$script:TRefresh       = 'IrancellTray:refresh'
$script:TLogin         = 'IrancellTray:login'
$script:TAccess        = 'IrancellTray:access'
$script:TModemOld      = 'IrancellTray:modem'   # used by an older test version; removed by -Forget
$script:LastErrorShown = $false

function Write-Log([string]$m) {
    try { Add-Content -Path $script:LogPath -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8 } catch { }
}

trap {
    Write-Log ('FATAL: ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message + ' @ line ' + $_.InvocationInfo.ScriptLineNumber)
    break
}

# Public client constants from the open-source client code (not secrets of your account).
$script:Static = @{
    device_name     = 'Web Linux'
    client_id       = '4725a997e94b372b1c26e425086f4a17'
    client_secret   = '7e9379a4d444a3c21cf28da6a032154dc4b644eba523e7684f71818dec3beeb7'
    client_version  = '4.3.3'
    installation_id = '678c8721-0285-4223-8fbf-d93b378b66e7'
}

# ---------- Windows Credential Manager ----------
function Save-Cred([string]$target, [string]$user, [string]$secret) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($secret)
    if ($bytes.Length -gt 2560) { throw ('Secret too large for Credential Manager (' + $bytes.Length + ' bytes).') }
    $c = New-Object IRCred.CREDENTIAL
    $c.Type = 1
    $c.TargetName = $target
    $c.UserName = $user
    $c.Persist = 2
    $c.CredentialBlobSize = $bytes.Length
    $c.CredentialBlob = [Runtime.InteropServices.Marshal]::AllocHGlobal($bytes.Length)
    try {
        [Runtime.InteropServices.Marshal]::Copy($bytes, 0, $c.CredentialBlob, $bytes.Length)
        if (-not [IRCred.Native]::CredWrite([ref]$c, 0)) {
            throw ('CredWrite failed, Win32 error ' + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
        }
    }
    finally {
        [Runtime.InteropServices.Marshal]::FreeHGlobal($c.CredentialBlob)
    }
}

function Read-Cred([string]$target) {
    $ptr = [IntPtr]::Zero
    if (-not [IRCred.Native]::CredRead($target, 1, 0, [ref]$ptr)) { return $null }
    try {
        $c = [System.Runtime.InteropServices.Marshal]::PtrToStructure($ptr, [type]'IRCred.CREDENTIAL')
        $bytes = New-Object byte[] $c.CredentialBlobSize
        if ($c.CredentialBlobSize -gt 0) {
            [Runtime.InteropServices.Marshal]::Copy($c.CredentialBlob, $bytes, 0, $c.CredentialBlobSize)
        }
        return @{ User = [string]$c.UserName; Secret = [System.Text.Encoding]::UTF8.GetString($bytes) }
    }
    finally {
        [void][IRCred.Native]::CredFree($ptr)
    }
}

function Remove-Cred([string]$target) {
    [void][IRCred.Native]::CredDelete($target, 1, 0)
}

# ---------- Irancell API ----------
function Invoke-Api {
    param([string]$Method, [string]$Path, [string]$Authorization, $Body)
    $headers = @{ 'Accept-Language' = 'en' }
    if ($Authorization) { $headers['Authorization'] = $Authorization }
    $params = @{ Uri = ($script:Base + $Path); Method = $Method; Headers = $headers; TimeoutSec = 30 }
    if ($null -ne $Body) {
        $params['Body'] = ($Body | ConvertTo-Json -Compress)
        $params['ContentType'] = 'application/json'
    }
    try {
        return Invoke-RestMethod @params
    }
    catch {
        $code = ''
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        $detail = [string]$_.ErrorDetails.Message
        if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
        throw ('API ' + $Path + ' failed. HTTP ' + $code + '. ' + $detail)
    }
}

function Invoke-Login([string]$phone, [string]$plain) {
    $body = @{ grant_type = 'password'; phone_number = $phone; password = $plain }
    foreach ($k in $script:Static.Keys) { $body[$k] = $script:Static[$k] }
    return Invoke-Api -Method 'POST' -Path '/authorization/v1/token' -Body $body
}

function Invoke-Refresh([string]$refreshToken, [string]$accessToken) {
    $body = @{ grant_type = 'refresh_token'; refresh_token = $refreshToken }
    foreach ($k in $script:Static.Keys) { $body[$k] = $script:Static[$k] }
    return Invoke-Api -Method 'POST' -Path '/authorization/v1/token' -Authorization $accessToken -Body $body
}

# ---------- Login dialog ----------
function Get-CredentialsDialog {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Irancell login'
    $form.Size = New-Object System.Drawing.Size(330, 215)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.TopMost = $true

    $l1 = New-Object System.Windows.Forms.Label
    $l1.Text = 'Phone (starts with 98):'
    $l1.Location = New-Object System.Drawing.Point(12, 15)
    $l1.AutoSize = $true
    $t1 = New-Object System.Windows.Forms.TextBox
    $t1.Location = New-Object System.Drawing.Point(12, 38)
    $t1.Size = New-Object System.Drawing.Size(290, 24)

    $l2 = New-Object System.Windows.Forms.Label
    $l2.Text = 'Password:'
    $l2.Location = New-Object System.Drawing.Point(12, 72)
    $l2.AutoSize = $true
    $t2 = New-Object System.Windows.Forms.TextBox
    $t2.Location = New-Object System.Drawing.Point(12, 95)
    $t2.Size = New-Object System.Drawing.Size(290, 24)
    $t2.UseSystemPasswordChar = $true

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'
    $ok.Location = New-Object System.Drawing.Point(120, 135)
    $ok.Size = New-Object System.Drawing.Size(80, 28)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.Location = New-Object System.Drawing.Point(212, 135)
    $cancel.Size = New-Object System.Drawing.Size(80, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    $form.Controls.AddRange(@($l1, $t1, $l2, $t2, $ok, $cancel))

    $result = $null
    $res = $form.ShowDialog()
    if ($res -eq [System.Windows.Forms.DialogResult]::OK -and $t1.Text.Trim() -and $t2.Text) {
        $result = @{ Phone = $t1.Text.Trim(); Password = $t2.Text }
    }
    $form.Dispose()
    return $result
}

# ---------- Balance ----------
function Get-Balance {
    # One-time migration from the old plain-text token file.
    if (Test-Path $script:OldState) {
        if (-not (Read-Cred $script:TRefresh)) {
            $old = Get-Content $script:OldState -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($old.refresh_token) { Save-Cred $script:TRefresh 'refresh' ([string]$old.refresh_token) }
        }
        Remove-Item $script:OldState -Force
        Write-Log 'Migrated token-state.json to Credential Manager.'
    }

    $refreshCred = Read-Cred $script:TRefresh
    $loginCred   = Read-Cred $script:TLogin
    $accessCred  = Read-Cred $script:TAccess
    $tok = $null

    if ($refreshCred) {
        try {
            $accessSecret = $null
            if ($accessCred) { $accessSecret = $accessCred.Secret }
            $tok = Invoke-Refresh $refreshCred.Secret $accessSecret
        }
        catch { Write-Log ('Refresh failed: ' + $_.Exception.Message) }
    }

    if (-not $tok -and $loginCred) {
        try { $tok = Invoke-Login $loginCred.User $loginCred.Secret }
        catch {
            $msg = $_.Exception.Message
            if ($msg -match 'HTTP (400|401|403)') {
                Remove-Cred $script:TLogin
                throw 'Saved password was rejected. Use "Change login" in the menu.'
            }
            throw
        }
    }

    if (-not $tok) {
        $p = Get-CredentialsDialog
        if (-not $p) { throw 'Login needed. Use "Change login" in the menu.' }
        $tok = Invoke-Login $p.Phone $p.Password
        Save-Cred $script:TLogin $p.Phone $p.Password
        $p = $null
        Write-Log 'Logged in; phone and password saved.'
    }

    $access = [string]$tok.access_token
    if (-not $access) { throw 'No access_token in the response.' }
    $newRefresh = [string]$tok.refresh_token
    if (-not $newRefresh -and $refreshCred) { $newRefresh = $refreshCred.Secret }
    if (-not $newRefresh) { throw 'No refresh_token in the response.' }
    Save-Cred $script:TRefresh 'refresh' $newRefresh
    Save-Cred $script:TAccess 'access' $access

    return Invoke-Api -Method 'GET' -Path '/sim/v3/account' -Authorization $access
}

function Get-RemainedMB($resp) {
    $ca = $resp.cumulative_amounts
    if ($ca.PSObject.Properties.Name -contains 'data') {
        $d = $ca.data
    } else {
        $d = @($ca | Where-Object { $_.type -eq 'data' }) | Select-Object -First 1
    }
    if ($null -eq $d) { throw 'No data balance found in the response.' }
    $v = [double]$d.remained
    $unit = 'MB'
    if ($d.PSObject.Properties.Name -contains 'remained_unit' -and $d.remained_unit) { $unit = [string]$d.remained_unit }
    if ($unit -eq 'GB') { return $v * 1024 }
    return $v
}

function Get-BalanceSummary($resp) {
    $mb = Get-RemainedMB $resp
    $gb = $mb / 1024
    if ($mb -ge 1024) {
        $big   = $gb.ToString('0.0', $script:Inv) + ' GB'
        $short = [math]::Floor($gb).ToString($script:Inv)
    } else {
        $big   = [math]::Round($mb).ToString($script:Inv) + ' MB'
        $short = '<1'
    }

    $days = $null
    if ($resp.active_offers) {
        $offer = @($resp.active_offers | Where-Object { $_.type -eq 'data' }) | Select-Object -First 1
        if ($offer) {
            $exp  = [datetime]::ParseExact([string]$offer.expiry_date, 'yyyy-MM-dd HH:mm:ss', $script:Inv)
            $days = [math]::Max(0, [math]::Ceiling(($exp - (Get-Date)).TotalDays))
        }
    }

    if ($gb -ge 5)     { $color = [System.Drawing.Color]::FromArgb(46, 160, 67) }
    elseif ($gb -ge 1) { $color = [System.Drawing.Color]::FromArgb(230, 140, 0) }
    else               { $color = [System.Drawing.Color]::FromArgb(200, 40, 40) }

    $tip = 'Left: ' + $big
    if ($null -ne $days) { $tip += ' | ' + $days + ' days' }
    return @{ Short = $short; Color = $color; Tip = $tip }
}

# ---------- Tray UI ----------
function New-StatusIcon([string]$text, [System.Drawing.Color]$color) {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.Color]::Transparent)

    $brush = New-Object System.Drawing.SolidBrush $color
    $g.FillEllipse($brush, 0, 0, 31, 31)

    $size = if ($text.Length -le 2) { 16 } else { 11 }
    $font = New-Object System.Drawing.Font('Segoe UI', $size, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $fmt  = New-Object System.Drawing.StringFormat
    $fmt.Alignment     = [System.Drawing.StringAlignment]::Center
    $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
    $rect = [System.Drawing.RectangleF]::new(0, 0, 32, 32)
    $g.DrawString($text, $font, [System.Drawing.Brushes]::White, $rect, $fmt)

    $hIcon = $bmp.GetHicon()
    $icon  = [System.Drawing.Icon]::FromHandle($hIcon)
    $clone = $icon.Clone()
    $icon.Dispose()
    [void][IRCred.NativeIcon]::DestroyIcon($hIcon)

    $fmt.Dispose(); $font.Dispose(); $brush.Dispose(); $g.Dispose(); $bmp.Dispose()
    return $clone
}

function Set-TrayStatus([string]$short, [System.Drawing.Color]$color, [string]$tip) {
    $newIcon = New-StatusIcon $short $color
    $old = $script:notify.Icon
    $script:notify.Icon = $newIcon
    if ($old) { $old.Dispose() }
    $script:notify.Text = $tip.Substring(0, [math]::Min(63, $tip.Length))
}

function Update-Balance {
    try {
        $resp = Get-Balance
        $s = Get-BalanceSummary $resp
        Set-TrayStatus $s.Short $s.Color $s.Tip
        Write-Log ('OK: ' + $s.Tip)
        $script:LastErrorShown = $false
    }
    catch {
        $msg = $_.Exception.Message
        Write-Log ('ERR [' + $_.Exception.GetType().FullName + ']: ' + $msg)
        Set-TrayStatus '?' ([System.Drawing.Color]::Gray) ('Error: ' + $msg)
        if (-not $script:LastErrorShown) {
            $script:notify.ShowBalloonTip(6000, 'Irancell data', $msg, [System.Windows.Forms.ToolTipIcon]::Warning)
            $script:LastErrorShown = $true
        }
    }
}

# ---------- Entry point ----------
if ($Forget) {
    Remove-Cred $script:TRefresh
    Remove-Cred $script:TLogin
    Remove-Cred $script:TAccess
    Remove-Cred $script:TModemOld
    if (Test-Path $script:OldState) { Remove-Item $script:OldState -Force }
    Write-Host 'Saved credentials removed.'
    exit
}

$script:notify = New-Object System.Windows.Forms.NotifyIcon
$script:notify.Icon    = New-StatusIcon '...' ([System.Drawing.Color]::Gray)
$script:notify.Text    = 'Loading...'
$script:notify.Visible = $true

$menu      = New-Object System.Windows.Forms.ContextMenuStrip
$miRefresh = $menu.Items.Add('Refresh now')
$miChange  = $menu.Items.Add('Change login')
$miExit    = $menu.Items.Add('Exit')
$script:notify.ContextMenuStrip = $menu

$miRefresh.add_Click({ Update-Balance })
$miChange.add_Click({
    Remove-Cred $script:TRefresh
    Remove-Cred $script:TLogin
    Remove-Cred $script:TAccess
    Update-Balance
})
$miExit.add_Click({
    $script:timer.Stop()
    $script:notify.Visible = $false
    $script:notify.Dispose()
    [System.Windows.Forms.Application]::Exit()
})
$script:notify.add_MouseClick({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Update-Balance }
})

$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = $script:BalanceMinutes * 60 * 1000
$script:timer.add_Tick({ Update-Balance })
$script:timer.Start()

Write-Log 'Started'
Update-Balance
[System.Windows.Forms.Application]::Run()
