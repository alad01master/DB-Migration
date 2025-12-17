this setup is with an assumption that the schema has been done in MySQL.

(1) pre-transfer

- make sure local_infile is torn on

- use this sql to check;
SHOW VARIABLES LIKE 'local_infile';

-use this sql to turn it on;
SET GLOBAL local_infile = 1;

(2) export from sql server
- configure csv filename, DB details and table name in configuration part in from_sqlserver.bat script. 

- run the script
- this script import table into csv file. 
- 1 run for 1 table

(3) import into MySQL
- configure csv filename, DB details and table name in configuration part in into_mysql.bat script. 

- run the script, type in MySQL password when prompt
- this script turn csv file into MySQL table
- 1 run for 1 table