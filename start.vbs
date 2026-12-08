' Starts the tray app completely hidden (no console window, no taskbar entry).
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\IrancellBalanceTray.ps1"""
CreateObject("WScript.Shell").Run cmd, 0, False
