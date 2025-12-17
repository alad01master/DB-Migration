@echo off
setlocal enabledelayedexpansion

REM ============================
REM CONFIGURATION
REM ============================
set MYSQL_HOST=localhost
set MYSQL_DB=unisoft
set MYSQL_USER=unisoft
set MYSQL_TABLE=person_person

set INPUT_FILE=export/testing.csv

REM ============================
REM IMPORT CSV INTO MYSQL
REM ============================
if not exist "%INPUT_FILE%" (
    echo Input CSV file "%INPUT_FILE%" not found. Stopping.
    exit /b 1
)

echo Importing "%INPUT_FILE%" into MySQL table %MYSQL_TABLE%...

mysql --local-infile=1 -h %MYSQL_HOST% -u %MYSQL_USER% -p %MYSQL_DB% ^
    -e "LOAD DATA LOCAL INFILE '%INPUT_FILE%' INTO TABLE %MYSQL_TABLE% FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"';"

if %ERRORLEVEL% EQU 0 (
    echo Import completed successfully.
) else (
    echo Import failed.
)

endlocal
pause
