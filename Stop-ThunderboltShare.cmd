@echo off
title Thunderbolt Share - Force Cleanup
chcp 65001 >nul
echo Removing all Thunderbolt peer drive mappings...
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$peer='169.254.10.20'; $pre='\\'+$peer+'\'; $n=0; Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object { $_.RemotePath -like ($pre+'*') } | ForEach-Object { $l=$_.LocalPath; Remove-SmbMapping -LocalPath $l -Force -ErrorAction SilentlyContinue; if (Get-SmbMapping -LocalPath $l -ErrorAction SilentlyContinue) { net use $l /delete /y 2>$null | Out-Null }; if (Get-SmbMapping -LocalPath $l -ErrorAction SilentlyContinue) { $k='HKCU:\Network\'+$l.TrimEnd(':'); if (Test-Path $k) { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue }; net use $l /delete /y 2>$null | Out-Null }; if (Get-SmbMapping -LocalPath $l -ErrorAction SilentlyContinue) { Write-Host ('  仍无法移除: '+$l) -ForegroundColor Red } else { Write-Host ('  已移除: '+$l) -ForegroundColor Green; $n++ } }; if ($n -eq 0) { Write-Host '  没有需要清理的雷雳盘符。' }; Write-Host ''; Get-SmbMapping -ErrorAction SilentlyContinue | Select-Object LocalPath,RemotePath,Status | Format-Table -AutoSize"
echo.
echo Done. Press any key to close...
pause >nul
