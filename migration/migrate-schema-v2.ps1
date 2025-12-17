# EXPORT MSSQL → MYSQL SCHEMA (Full Schema Export)
# Option B: export tables with columns, PKs, unique constraints, indexes, foreign keys.
# Tested conceptually; adapt connection parameters and run in PowerShell 7+.

# ---------- CONFIG ----------
$SqlServer   = "localhost"
$SqlUser     = "unisoft"
$SqlPassword = "Test@1234"
$SqlDatabase = "unisoft"
$OutputFile  = "mysql_schema_full.sql"
$IncludeSchemas = @("dbo")    # set to @() for all schemas; or list specific schemas to export

# ---------- UTIL ----------
function QuoteIdentifier($schema, $name) {
    # returns `schema`.`name` or `name` if schema is null
    if ($null -ne $schema -and $schema -ne "") {
        return "`$schema`.`$name`"
    } else {
        return "`$name`"
    }
}

function EscapeSqlString($s) {
    if ($null -eq $s) { return "" }
    # Replace single quote by two single quotes for SQL
    return $s -replace "'", "''"
}

# Convert MSSQL default expressions to MySQL-friendly defaults (best-effort)
function Convert-DefaultExpression($expr, $datatype, [bool]$isComputed) {
    if ($null -eq $expr -or $expr.Trim() -eq "") { return $null }
    if ($isComputed) { return $null } # computed columns should not get default
    $e = $expr.Trim()
    # Remove surrounding parentheses added by MSSQL defaults like ((0)) or (N'abc')
    while ($e.StartsWith("(") -and $e.EndsWith(")")) {
        $e = $e.Substring(1, $e.Length - 2).Trim()
    }
    # Remove leading N'...' prefix for unicode string literals
    if ($e -match "^N'(.*)'$") {
        $val = $Matches[1]
        return "'" + (EscapeSqlString $val) + "'"
    }
    if ($e -match "^'(.*)'$") {
        $val = $Matches[1]
        return "'" + (EscapeSqlString $val) + "'"
    }
    # Common MSSQL functions -> MySQL
    $ue = $e.ToUpper()
    if ($ue -match "GETDATE\(\)" -or $ue -match "SYSUTCDATETIME\(\)" -or $ue -match "GETUTCDATE\(\)") {
        # DATETIME defaults -> CURRENT_TIMESTAMP (useful for created_at)
        return "CURRENT_TIMESTAMP"
    }
    if ($ue -match "NEWID\(\)") {
        return "UUID()"
    }
    if ($ue -match "('.*')") {
        # fallback string-like
        return "'" + (EscapeSqlString $e.Trim("'")) + "'"
    }
    # If numeric type, return as-is (no quotes)
    $numericTypes = @("int","bigint","smallint","tinyint","decimal","numeric","float","real","money")
    if ($numericTypes -contains $datatype.ToLower()) {
        # ensure expression is numeric
        if ($e -match "^[\d\.\-]+$") { return $e } else { return $null }
    }
    # For bit map to tinyint(1): convert (0)/(1)
    if ($datatype.ToLower() -eq "bit" -and ($e -match "^(0|1)$")) {
        return $e
    }
    # fallback: quote safely
    return "'" + (EscapeSqlString $e) + "'"
}

# MSSQL -> MySQL type mapper (improved)
function Convert-Type($type, $charMaxLen, $precision, $scale) {
    $t = $type.ToLower()
    switch ($t) {
        "int"        { return "INT" }
        "bigint"     { return "BIGINT" }
        "smallint"   { return "SMALLINT" }
        "tinyint"    { return "TINYINT" }
        "bit"        { return "TINYINT(1)" }
        "nvarchar" {
            if ($charMaxLen -eq $null -or $charMaxLen -le 0 -or $charMaxLen -ge 4000) { return "LONGTEXT" } # nvarchar(max)
            return "VARCHAR($charMaxLen)"
        }
        "varchar" {
            if ($charMaxLen -eq $null -or $charMaxLen -le 0 -or $charMaxLen -ge 8000) { return "LONGTEXT" } # varchar(max)
            return "VARCHAR($charMaxLen)"
        }
        "nchar"     { return "CHAR($charMaxLen)" }
        "char"      { return "CHAR($charMaxLen)" }
        "text"      { return "TEXT" }
        "ntext"     { return "TEXT" }
        "datetime"  { return "DATETIME" }
        "datetime2" { return "DATETIME(6)" }
        "datetimeoffset" { return "DATETIME(6)" }
        "smalldatetime" { return "DATETIME" }
        "date"      { return "DATE" }
        "time"      { return "TIME" }
        "timestamp" { return "TIMESTAMP" }
        "decimal"   {
            if ($precision -and $scale) { return "DECIMAL($precision,$scale)" }
            elseif ($precision) { return "DECIMAL($precision,0)" }
            else { return "DECIMAL(18,2)" }
        }
        "numeric"   {
            if ($precision -and $scale) { return "DECIMAL($precision,$scale)" }
            else { return "DECIMAL(18,2)" }
        }
        "money"     { return "DECIMAL(19,4)" }
        "smallmoney"{ return "DECIMAL(10,4)" }
        "float"     { return "DOUBLE" }
        "real"      { return "FLOAT" }
        "uniqueidentifier" { return "CHAR(36)" }
        "varbinary" {
            if ($charMaxLen -eq $null -or $charMaxLen -le 0 -or $charMaxLen -ge 8000) { return "LONGBLOB" }
            return "VARBINARY($charMaxLen)"
        }
        "binary"    { return "BINARY($charMaxLen)" }
        "image"     { return "LONGBLOB" }
        default     { return "TEXT" }
    }
}

# ---------- CONNECT ----------
Add-Type -AssemblyName "System.Data"
$connString = "Server=$SqlServer;Database=$SqlDatabase;User ID=$SqlUser;Password=$SqlPassword;TrustServerCertificate=True;"
$conn = New-Object System.Data.SqlClient.SqlConnection $connString
$conn.Open()

# ---------- QUERIES ----------
# 1) Columns with defaults and computed/identity info
$colSql = @"
SELECT
  c.TABLE_SCHEMA,
  c.TABLE_NAME,
  c.COLUMN_NAME,
  c.ORDINAL_POSITION,
  c.DATA_TYPE,
  c.CHARACTER_MAXIMUM_LENGTH,
  c.NUMERIC_PRECISION,
  c.NUMERIC_SCALE,
  c.IS_NULLABLE,
  dc.definition AS COLUMN_DEFAULT,
  COLUMNPROPERTY(OBJECT_ID(QUOTENAME(c.TABLE_SCHEMA) + '.' + QUOTENAME(c.TABLE_NAME)), c.COLUMN_NAME, 'IsIdentity') AS IsIdentity,
  COLUMNPROPERTY(OBJECT_ID(QUOTENAME(c.TABLE_SCHEMA) + '.' + QUOTENAME(c.TABLE_NAME)), c.COLUMN_NAME, 'IsComputed') AS IsComputed,
  c.COLLATION_NAME
FROM INFORMATION_SCHEMA.COLUMNS c
LEFT JOIN sys.columns sc ON sc.object_id = OBJECT_ID(QUOTENAME(c.TABLE_SCHEMA) + '.' + QUOTENAME(c.TABLE_NAME)) AND sc.name = c.COLUMN_NAME
LEFT JOIN sys.default_constraints dc ON dc.parent_object_id = OBJECT_ID(QUOTENAME(c.TABLE_SCHEMA) + '.' + QUOTENAME(c.TABLE_NAME)) AND dc.parent_column_id = sc.column_id
WHERE (@IncludeSchemasCount = 0 OR c.TABLE_SCHEMA IN ({0}))
ORDER BY c.TABLE_SCHEMA, c.TABLE_NAME, c.ORDINAL_POSITION;
"@

# Prepare schema filter param
if ($IncludeSchemas.Count -eq 0) {
    $colSql = $colSql -replace "\(\{0\}\)","''"  # no filter
    $colSql = $colSql -replace "WHERE \(@IncludeSchemasCount = 0 OR c.TABLE_SCHEMA IN \(\)\)",""
    $paramInclude = $null
} else {
    # build quoted list for injection into SQL string (safe because these are schema names assumed trusted)
    $schemaList = ($IncludeSchemas | ForEach-Object { "'" + $_ + "'" }) -join ","
    $colSql = $colSql -f $schemaList
    $colSql = $colSql -replace "@IncludeSchemasCount = 0 OR ", ""
    $paramInclude = $true
}

$cmd = $conn.CreateCommand()
$cmd.CommandText = $colSql
$reader = $cmd.ExecuteReader()
$cols = New-Object System.Collections.ArrayList
while ($reader.Read()) {
    $cols.Add( [PSCustomObject]@{
        TABLE_SCHEMA = $reader["TABLE_SCHEMA"]
        TABLE_NAME   = $reader["TABLE_NAME"]
        COLUMN_NAME  = $reader["COLUMN_NAME"]
        ORDINAL_POSITION = [int]$reader["ORDINAL_POSITION"]
        DATA_TYPE    = $reader["DATA_TYPE"]
        CHARACTER_MAXIMUM_LENGTH = if ($reader["CHARACTER_MAXIMUM_LENGTH"] -eq [System.DBNull]::Value) { $null } else { [int]$reader["CHARACTER_MAXIMUM_LENGTH"] }
        NUMERIC_PRECISION = if ($reader["NUMERIC_PRECISION"] -eq [System.DBNull]::Value) { $null } else { [int]$reader["NUMERIC_PRECISION"] }
        NUMERIC_SCALE = if ($reader["NUMERIC_SCALE"] -eq [System.DBNull]::Value) { $null } else { [int]$reader["NUMERIC_SCALE"] }
        IS_NULLABLE = $reader["IS_NULLABLE"]
        COLUMN_DEFAULT = if ($reader["COLUMN_DEFAULT"] -eq [System.DBNull]::Value) { $null } else { $reader["COLUMN_DEFAULT"] }
        IsIdentity = if ($reader["IsIdentity"] -eq [System.DBNull]::Value) { 0 } else { [int]$reader["IsIdentity"] }
        IsComputed = if ($reader["IsComputed"] -eq [System.DBNull]::Value) { 0 } else { [int]$reader["IsComputed"] }
        COLLATION_NAME = if ($reader["COLLATION_NAME"] -eq [System.DBNull]::Value) { $null } else { $reader["COLLATION_NAME"] }
    })
}
$reader.Close()

# 2) Primary keys and unique constraints (INFORMATION_SCHEMA)
$pkSql = @"
SELECT
 tc.TABLE_SCHEMA, tc.TABLE_NAME, tc.CONSTRAINT_NAME, tc.CONSTRAINT_TYPE,
 k.COLUMN_NAME, k.ORDINAL_POSITION
FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS tc
JOIN INFORMATION_SCHEMA.KEY_COLUMN_USAGE k ON k.CONSTRAINT_NAME = tc.CONSTRAINT_NAME AND k.TABLE_NAME = tc.TABLE_NAME AND k.TABLE_SCHEMA = tc.TABLE_SCHEMA
WHERE tc.CONSTRAINT_TYPE IN ('PRIMARY KEY','UNIQUE')
ORDER BY tc.TABLE_SCHEMA, tc.TABLE_NAME, tc.CONSTRAINT_NAME, k.ORDINAL_POSITION;
"@
$cmd = $conn.CreateCommand(); $cmd.CommandText = $pkSql
$reader = $cmd.ExecuteReader()
$constraints = @{}
while ($reader.Read()) {
    $key = "$($reader.TABLE_SCHEMA).$($reader.TABLE_NAME).$($reader.CONSTRAINT_NAME)"
    if (-not $constraints.ContainsKey($key)) { $constraints[$key] = [ordered]@{ TABLE_SCHEMA=$reader.TABLE_SCHEMA; TABLE_NAME=$reader.TABLE_NAME; CONSTRAINT_NAME=$reader.CONSTRAINT_NAME; CONSTRAINT_TYPE=$reader.CONSTRAINT_TYPE; COLUMNS=@() } }
    $constraints[$key].COLUMNS += $reader.COLUMN_NAME
}
$reader.Close()

# 3) Indexes (non-unique)
$indexSql = @"
SELECT s.name AS schema_name, t.name AS table_name, i.name AS index_name, i.is_unique, ic.key_ordinal, c.name AS column_name
FROM sys.indexes i
JOIN sys.objects t ON t.object_id = i.object_id
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN sys.columns c ON c.object_id = i.object_id AND c.column_id = ic.column_id
WHERE t.type = 'U' AND i.is_primary_key = 0
ORDER BY s.name, t.name, i.name, ic.key_ordinal;
"@
$cmd = $conn.CreateCommand(); $cmd.CommandText = $indexSql
$reader = $cmd.ExecuteReader()
$indexes = @{}
while ($reader.Read()) {
    $key = "$($reader.schema_name).$($reader.table_name).$($reader.index_name)"
    if (-not $indexes.ContainsKey($key)) { $indexes[$key] = [ordered]@{ SCHEMA=$reader.schema_name; TABLE=$reader.table_name; INDEX_NAME=$reader.index_name; IS_UNIQUE = [bool]$reader.is_unique; COLUMNS=@() } }
    $indexes[$key].COLUMNS += $reader.column_name
}
$reader.Close()

# 4) Foreign keys
$fkSql = @"
SELECT
  sch.name AS schema_name,
  t.name AS table_name,
  fk.name AS fk_name,
  pc.name AS parent_column,
  rc.name AS referenced_column,
  rs.name AS referenced_schema,
  rt.name AS referenced_table,
  fk.delete_referential_action_desc AS on_delete,
  fk.update_referential_action_desc AS on_update,
  fk.is_disabled
FROM sys.foreign_keys fk
JOIN sys.foreign_key_columns fkc ON fk.object_id = fkc.constraint_object_id
JOIN sys.tables t ON t.object_id = fkc.parent_object_id
JOIN sys.schemas sch ON sch.schema_id = t.schema_id
JOIN sys.columns pc ON pc.object_id = fkc.parent_object_id AND pc.column_id = fkc.parent_column_id
JOIN sys.tables rt ON rt.object_id = fkc.referenced_object_id
JOIN sys.schemas rs ON rs.schema_id = rt.schema_id
JOIN sys.columns rc ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id
ORDER BY sch.name, t.name, fk.name, fkc.constraint_column_id;
"@
$cmd = $conn.CreateCommand(); $cmd.CommandText = $fkSql
$reader = $cmd.ExecuteReader()
$fks = @{}
while ($reader.Read()) {
    $key = "$($reader.schema_name).$($reader.table_name).$($reader.fk_name)"
    if (-not $fks.ContainsKey($key)) {
        $fks[$key] = [ordered]@{
            SCHEMA = $reader.schema_name
            TABLE  = $reader.table_name
            FK_NAME = $reader.fk_name
            PARENT_COLUMNS = @()
            REFERENCED_SCHEMA = $reader.referenced_schema
            REFERENCED_TABLE  = $reader.referenced_table
            REFERENCED_COLUMNS = @()
            ON_DELETE = $reader.on_delete
            ON_UPDATE = $reader.on_update
            IS_DISABLED = $reader.is_disabled
        }
    }
    $fks[$key].PARENT_COLUMNS += $reader.parent_column
    $fks[$key].REFERENCED_COLUMNS += $reader.referenced_column
}
$reader.Close()

# ---------- BUILD SQL ----------
$sqlLines = New-Object System.Collections.ArrayList
$sqlLines.Add("SET NAMES utf8mb4;") > $null
$sqlLines.Add("SET FOREIGN_KEY_CHECKS = 0;") > $null
$sqlLines.Add("") > $null

# Group columns by table schema + table
$grouped = $cols | Group-Object @{ Expression = { "$($_.TABLE_SCHEMA).$($_.TABLE_NAME)" } }

foreach ($g in $grouped) {
    $sample = $g.Group[0]
    $schemaName = $sample.TABLE_SCHEMA
    $tableName  = $sample.TABLE_NAME
    $createHeader = "-- ================================"
    $sqlLines.Add($createHeader) > $null
    $sqlLines.Add("-- TABLE: $schemaName.$tableName") > $null
    $sqlLines.Add($createHeader) > $null

    # Drop + create using schema-qualified names
    $sqlLines.Add("DROP TABLE IF EXISTS " + QuoteIdentifier($schemaName, $tableName) + ";") > $null
    $sqlLines.Add("CREATE TABLE " + QuoteIdentifier($schemaName, $tableName) + " (") > $null

    $colDefs = @()
    # build column defs
    foreach ($col in $g.Group | Sort-Object ORDINAL_POSITION) {
        $colName = $col.COLUMN_NAME
        $mysqlType = Convert-Type $col.DATA_TYPE $col.CHARACTER_MAXIMUM_LENGTH $col.NUMERIC_PRECISION $col.NUMERIC_SCALE
        $isNull = if ($col.IS_NULLABLE -eq "YES") { "NULL" } else { "NOT NULL" }
        $autoInc = if ($col.IsIdentity -eq 1) { "AUTO_INCREMENT" } else { "" }
        $isComputed = ($col.IsComputed -eq 1)
        # convert default
        $defaultExpr = Convert-DefaultExpression $col.COLUMN_DEFAULT $col.DATA_TYPE $isComputed
        # TEXT/BLOB cannot have default in MySQL
        if ($mysqlType -match "TEXT|BLOB") { $defaultExpr = $null }
        # build column line
        $line = "  " + "`$colName`" + " " + $mysqlType + " " + $isNull
        if ($defaultExpr) {
            $line += " DEFAULT " + $defaultExpr
        }
        if ($autoInc) { $line += " " + $autoInc }
        if ($isComputed) {
            # don't attempt to translate expression; add original expression as comment
            if ($col.COLUMN_DEFAULT -ne $null) {
                $commentText = "COMPUTED; original definition: " + $col.COLUMN_DEFAULT
            } else {
                $commentText = "COMPUTED column"
            }
            $line += " /* $commentText */"
        }
        $colDefs += $line
    }

    # Primary key / Unique constraints inline (group by table)
    # find pk constraints for this table
    $pkList = @()
    foreach ($key in $constraints.Keys) {
        $c = $constraints[$key]
        if ($c.TABLE_SCHEMA -eq $schemaName -and $c.TABLE_NAME -eq $tableName -and $c.CONSTRAINT_TYPE -eq "PRIMARY KEY") {
            $colsPk = $c.COLUMNS | ForEach-Object { "`$_`" } -join ", "
            $pkList += "  PRIMARY KEY ($colsPk)"
        } elseif ($c.TABLE_SCHEMA -eq $schemaName -and $c.TABLE_NAME -eq $tableName -and $c.CONSTRAINT_TYPE -eq "UNIQUE") {
            $colsUq = $c.COLUMNS | ForEach-Object { "`$_`" } -join ", "
            $colDefs += "  UNIQUE KEY `"+$c.CONSTRAINT_NAME+"` ("+$colsUq+")"
        }
    }

    # combine column defs and PKs
    $allDefs = @($colDefs + $pkList) -join ",`r`n"
    $sqlLines.Add($allDefs) > $null
    $sqlLines.Add(") ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;") > $null
    $sqlLines.Add("") > $null

    # Add non-PK indexes after table (CREATE INDEX)
    foreach ($idxKey in $indexes.Keys) {
        $idx = $indexes[$idxKey]
        if ($idx.SCHEMA -eq $schemaName -and $idx.TABLE -eq $tableName) {
            $indexCols = $idx.COLUMNS | ForEach-Object { "`$_`" } -join ", "
            if ($idx.IS_UNIQUE) {
                $sqlLines.Add("ALTER TABLE " + QuoteIdentifier($schemaName, $tableName) + " ADD UNIQUE KEY `" + $idx.INDEX_NAME + "` (" + $indexCols + ");")
            } else {
                $sqlLines.Add("CREATE INDEX `" + $idx.INDEX_NAME + "` ON " + QuoteIdentifier($schemaName, $tableName) + " (" + $indexCols + ");")
            }
        }
    }
    $sqlLines.Add("") > $null
}

# After all tables, add foreign keys (use ALTER TABLE ADD CONSTRAINT to avoid ordering issues)
foreach ($fkKey in $fks.Keys) {
    $fk = $fks[$fkKey]
    $schemaName = $fk.SCHEMA
    $tableName  = $fk.TABLE
    $parentCols = ($fk.PARENT_COLUMNS | ForEach-Object { "`$_`" }) -join ", "
    $refCols    = ($fk.REFERENCED_COLUMNS | ForEach-Object { "`$_`" }) -join ", "
    $refTable   = QuoteIdentifier($fk.REFERENCED_SCHEMA, $fk.REFERENCED_TABLE)
    $onDelete = $fk.ON_DELETE
    $onUpdate = $fk.ON_UPDATE
    $disabled = $fk.IS_DISABLED
    $constraintName = $fk.FK_NAME
    if ($disabled) { $sqlLines.Add("-- FK $constraintName on $schemaName.$tableName is disabled; skipping") > $null; continue }
    $alter = "ALTER TABLE " + QuoteIdentifier($schemaName, $tableName) + " ADD CONSTRAINT `" + $constraintName + "` FOREIGN KEY (" + $parentCols + ") REFERENCES " + $refTable + " (" + $refCols + ")"
    if ($onDelete -and $onDelete -ne "NO_ACTION") { $alter += " ON DELETE " + $onDelete }
    if ($onUpdate -and $onUpdate -ne "NO_ACTION") { $alter += " ON UPDATE " + $onUpdate }
    $alter += ";"
    $sqlLines.Add($alter) > $null
}

$sqlLines.Add("") > $null
$sqlLines.Add("SET FOREIGN_KEY_CHECKS = 1;") > $null

# ---------- WRITE FILE ----------
[System.IO.File]::WriteAllLines($OutputFile, $sqlLines, [System.Text.Encoding]::UTF8)

$conn.Close()
Write-Host "MySQL schema exported → $OutputFile"
