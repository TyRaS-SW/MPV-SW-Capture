Set objShell = CreateObject("WScript.Shell")
objShell.Run "mpv.exe --script="".\data\script\mscl_launcher.lua"" --script-opts=skip=1", 0, False
