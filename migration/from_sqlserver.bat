@echo off
setlocal enabledelayedexpansion

REM ============================
REM CONFIGURATION
REM ============================
set MSSQL_SERVER=localhost
set MSSQL_DB=unisoft
set MSSQL_USER=unisoft
set MSSQL_PASS=UNISOFT@3
set MSSQL_TABLE=[dbo].[tbl_formatteddata_2022q3]

set OUTPUT_DIR=export
set OUTPUT_FILE=%OUTPUT_DIR%\testing.csv

if not exist "%OUTPUT_DIR%" mkdir "%OUTPUT_DIR%"

REM ============================
REM EXPORT TABLE TO CSV
REM ============================
echo Exporting table %MSSQL_TABLE% from SQL Server...

sqlcmd -S "%MSSQL_SERVER%" -U "%MSSQL_USER%" -P "%MSSQL_PASS%" -d "%MSSQL_DB%" ^
       -s"," -W -f 65001 -h-1 -Q "SET NOCOUNT ON; SELECT * FROM %MSSQL_TABLE%;" > "%OUTPUT_FILE%"

echo Removing UTF-8 BOM if exists...
powershell -Command ^
 "$path='%OUTPUT_FILE%';" ^
  "$fs=[System.IO.File]::OpenRead($path);" ^
  "$bytes = New-Object byte[] 3; $fs.Read($bytes,0,3) | Out-Null;" ^
  "$hasBOM = ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF);" ^
  "$fs.Close();" ^
  "if ($hasBOM) {" ^
  "  $tmp = $path + '.tmp';" ^
  "  $in = [System.IO.File]::OpenRead($path);" ^
  "  $out = [System.IO.File]::OpenWrite($tmp);" ^
  "  $in.Seek(3,0) | Out-Null;" ^
  "  $buffer = New-Object byte[] 65536;" ^
  "  while (($read = $in.Read($buffer,0,$buffer.Length)) -gt 0) { $out.Write($buffer,0,$read) };" ^
  "  $in.Close(); $out.Close();" ^
  "  Move-Item -Force $tmp $path;" ^
  "}"


if exist "%OUTPUT_FILE%" (
    echo Export completed successfully. File saved at "%OUTPUT_FILE%"
) else (
    echo Export failed.
)

endlocal
pause
