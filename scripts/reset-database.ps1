<#
.SYNOPSIS
    Xóa và nạp lại toàn bộ database PetDream bằng một lệnh.

.DESCRIPTION
    Kết nối được đọc từ đúng file mà website dùng: Web.config -> connectionStrings configSource
    (ConnectionStrings.example.config hoặc ConnectionStrings.config trên máy), chuỗi "PetDream".
    Hỗ trợ Windows Authentication và SQL Authentication (User ID/Password), Encrypt và
    TrustServerCertificate. Mặc định chỉ chạy với SQL Server trên chính máy này.

    0. Đọc chuỗi kết nối của website.
    1. Khởi động (hoặc tạo) instance LocalDB nếu chuỗi kết nối dùng LocalDB.
    2. Xóa database PetDream cũ (ngắt mọi kết nối đang mở, kể cả IIS Express).
    3. Chạy toàn bộ migration trong database/ theo đúng thứ tự của database/README.md.
    4. Băm mật khẩu bằng chính BCrypt.Net-Next của website rồi tạo sẵn 3 tài khoản demo
       (khách, admin, staff) và chạy database/demo/001_prepare_demo.sql.

    Không cần đăng ký tay hay tự băm bcrypt nữa. Chỉ dùng cho database phát triển/demo.

.EXAMPLE
    .\scripts\reset-database.ps1
.EXAMPLE
    .\scripts\reset-database.ps1 -Server '.\SQLEXPRESS'   # ghi đè server, giữ cách xác thực trong cấu hình
.EXAMPLE
    .\scripts\reset-database.ps1 -Force -MatKhau 'MatKhauRieng@1'
.EXAMPLE
    .\scripts\reset-database.ps1 -GiuDatabase     # không xóa, chỉ chạy lại migration + seed
#>
[CmdletBinding()]
param(
    [string]$Server,                 # bỏ trống = lấy Data Source từ cấu hình của website
    [string]$CauHinh,                # bỏ trống = file mà Web.config đang trỏ tới
    [string]$MatKhau = 'PetDream@123',
    [switch]$Force,
    [switch]$GiuDatabase,
    [switch]$BoQuaDemo,
    [switch]$XoaAnhTaiLen,
    [string]$ThuMucDuLieu,
    [switch]$ChoPhepMayKhac          # cho phép server không nằm trên máy này (cẩn thận: script XÓA database)
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$DbDir = Join-Path $Root 'database'
$WebDir = Join-Path $Root 'src\PetDream.Web'
$DbName = 'PetDream'   # tên database được cố định trong các file SQL (USE PetDream)

# Thứ tự theo database/README.md, thêm 026 (ảnh chụp thật) ở cuối.
$Migrations = @(
    '001_catalog_schema.sql', '002_catalog_procedures.sql', '003_catalog_seed.sql',
    '004_accounts_schema.sql', '005_accounts_procedures.sql', '022_session_cart_procedures.sql',
    '007_orders_schema.sql', '008_orders_procedures.sql', '011_catalog_integrity_schema.sql',
    '010_admin_catalog_procedures.sql', '013_admin_accounts_procedures.sql',
    '016_admin_orders_schema.sql', '017_admin_orders_procedures.sql', '025_order_code_integrity.sql',
    '024_admin_dashboard_procedures.sql', '019_pet_reviews_schema.sql', '020_pet_reviews_read.sql',
    '021_pet_reviews_write.sql', '026_catalog_real_photos.sql'
)

$DemoAccounts = @(
    @{ HoTen = 'Khách demo';       Email = 'demo-khach@petdream.test'; DienThoai = '0810000010' },
    @{ HoTen = 'Quản trị demo';    Email = 'demo-admin@petdream.test'; DienThoai = '0810000011' },
    @{ HoTen = 'Nhân viên demo';   Email = 'demo-staff@petdream.test'; DienThoai = '0810000012' }
)

function Write-Step([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Magenta }

function Get-CsValue($Builder, [string[]]$Names) {
    foreach ($n in $Names) {
        $v = $null
        if ($Builder.TryGetValue($n, [ref]$v) -and "$v".Trim()) { return "$v".Trim() }
    }
    return $null
}

function Test-CsTrue([string]$Value) { return $Value -and ($Value -match '^(true|yes|sspi|strict|mandatory)$') }

function Read-WebConnection {
    # Đọc giống website: Web.config -> <connectionStrings configSource="..."> hoặc khai báo trực tiếp.
    $webConfig = Join-Path $WebDir 'Web.config'
    if ($CauHinh) {
        $file = (Resolve-Path -LiteralPath $CauHinh).Path
    } else {
        [xml]$web = Get-Content -LiteralPath $webConfig -Raw -Encoding UTF8
        $node = $web.configuration.connectionStrings
        if (-not $node) { throw 'Web.config không có <connectionStrings>.' }
        $source = $node.GetAttribute('configSource')
        $file = if ($source) { Join-Path $WebDir $source } else { $webConfig }
    }
    if (-not (Test-Path -LiteralPath $file)) {
        throw "Web.config trỏ tới $file nhưng file không tồn tại. Tạo file đó (chép từ ConnectionStrings.example.config) hoặc sửa configSource."
    }
    [xml]$xml = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    $add = $xml.SelectSingleNode("//connectionStrings/add[@name='PetDream'] | /connectionStrings/add[@name='PetDream']")
    if (-not $add) { throw "Không thấy chuỗi kết nối name=""PetDream"" trong $file." }

    $b = New-Object System.Data.Common.DbConnectionStringBuilder
    $b.set_ConnectionString($add.GetAttribute('connectionString'))   # gán thuộc tính trực tiếp sẽ bị PowerShell coi là thêm key
    if (Get-CsValue $b @('AttachDbFilename', 'Extended Properties', 'Initial File Name')) {
        throw 'Chuỗi kết nối dùng AttachDbFilename, script chưa hỗ trợ. Hãy dùng Initial Catalog=PetDream.'
    }
    return [pscustomobject]@{
        File       = $file
        Server     = Get-CsValue $b @('Data Source', 'Server', 'Address', 'Addr', 'Network Address')
        Database   = Get-CsValue $b @('Initial Catalog', 'Database')
        Integrated = Test-CsTrue (Get-CsValue $b @('Integrated Security', 'Trusted_Connection'))
        User       = Get-CsValue $b @('User ID', 'UID', 'User')
        Password   = Get-CsValue $b @('Password', 'PWD')
        Encrypt    = Test-CsTrue (Get-CsValue $b @('Encrypt'))
        Trust      = Test-CsTrue (Get-CsValue $b @('TrustServerCertificate', 'Trust Server Certificate'))
    }
}

function Test-LocalServer([string]$DataSource) {
    if ($DataSource -match '^\(localdb\)\\') { return $true }
    $hostPart = ($DataSource -replace '^(tcp|np|lpc):', '') -replace '[\\,].*$', ''
    return $hostPart -in @('.', '(local)', 'localhost', '127.0.0.1', '::1', $env:COMPUTERNAME)
}

function Get-SqlCmd($Conn) {
    $cmd = Get-Command sqlcmd -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw 'Không tìm thấy sqlcmd. Cài "SQL Server Command Line Utilities" (đi kèm SSMS/Visual Studio) hoặc: winget install Microsoft.Sqlcmd'
    }
    $help = (& $cmd.Source '-?' 2>&1 | Out-String)
    # sqlcmd 18+ / go-sqlcmd mặc định bắt buộc mã hóa (-N[s|m|o]); bản 17 thì mặc định không mã hóa.
    $isV18 = ($help -match 's\|m\|o') -or ($help -match '--encrypt-connection')
    $extra = @()
    if ($Conn.Server -match '^\(localdb\)\\') {
        if ($isV18) { $extra += '-No' }          # LocalDB không hỗ trợ TLS
    } else {
        if ($Conn.Encrypt) { $extra += '-N' } elseif ($isV18) { $extra += '-No' }
        if ($Conn.Trust) { $extra += '-C' }
    }
    if ($Conn.Integrated -or -not $Conn.User) {
        $extra += '-E'
    } else {
        # Mật khẩu đi qua biến môi trường SQLCMDPASSWORD, không lộ trên dòng lệnh.
        $extra += @('-U', $Conn.User)
        $env:SQLCMDPASSWORD = $Conn.Password
    }
    return @{ Path = $cmd.Source; Extra = $extra }
}

function Invoke-Sql {
    param([string]$File, [string]$Query, [string]$Database = 'master')
    $sqlArgs = @('-S', $Server, '-d', $Database, '-b', '-I', '-f', '65001', '-h', '-1', '-W') + $script:SqlCmd.Extra
    if ($File) { $sqlArgs += @("-i", $File) } else { $sqlArgs += @("-Q", $Query) }
    $output = & $script:SqlCmd.Path @sqlArgs 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        $output | ForEach-Object { Write-Host "    $_" -ForegroundColor Red }
        $name = if ($File) { Split-Path -Leaf $File } else { 'truy vấn' }
        throw "sqlcmd lỗi khi chạy $name (mã $code)."
    }
    return $output
}

function Get-BCryptType {
    # Ưu tiên DLL Visual Studio đã chép vào Bin; nếu chưa build thì lấy từ thư mục packages của NuGet.
    $candidates = @(
        @{ Dir = Join-Path $WebDir 'Bin'; Deps = @('System.Runtime.CompilerServices.Unsafe.dll', 'System.Buffers.dll', 'System.Numerics.Vectors.dll', 'System.Memory.dll') },
        @{ Dir = Join-Path $Root 'packages\BCrypt.Net-Next.4.2.0\lib\net48'; Deps = @() }
    )
    foreach ($c in $candidates) {
        $dll = Join-Path $c.Dir 'BCrypt-Net-Next.dll'
        if (-not (Test-Path $dll)) { continue }
        if ($PSVersionTable.PSEdition -ne 'Core') {
            foreach ($d in $c.Deps) {
                $p = Join-Path $c.Dir $d
                if (Test-Path $p) { [void][Reflection.Assembly]::LoadFrom($p) }
            }
            if ($c.Deps.Count -eq 0) {
                # Nạp phụ thuộc từ packages khi dùng DLL trong packages trên Windows PowerShell 5.1.
                foreach ($pkg in @('System.Runtime.CompilerServices.Unsafe.6.1.2\lib\net462\System.Runtime.CompilerServices.Unsafe.dll',
                                   'System.Buffers.4.6.1\lib\net462\System.Buffers.dll',
                                   'System.Numerics.Vectors.4.6.1\lib\net462\System.Numerics.Vectors.dll',
                                   'System.Memory.4.6.3\lib\net462\System.Memory.dll')) {
                    $p = Join-Path $Root "packages\$pkg"
                    if (Test-Path $p) { [void][Reflection.Assembly]::LoadFrom($p) }
                }
            }
        }
        [void][Reflection.Assembly]::LoadFrom($dll)
        return
    }
    throw 'Không tìm thấy BCrypt-Net-Next.dll. Mở PetDream.sln, Restore NuGet Packages rồi Build Solution một lần.'
}

function ConvertTo-SqlLiteral([string]$Value) { return "N'" + $Value.Replace("'", "''") + "'" }

# ------------------------------------------------------------------------------------------
trap { Remove-Item Env:SQLCMDPASSWORD -ErrorAction SilentlyContinue; break }

Write-Host 'PetDream - nạp lại database' -ForegroundColor Cyan
$Conn = Read-WebConnection
if ($Server) { $Conn.Server = $Server }
$Server = $Conn.Server
if (-not $Server) { throw "Chuỗi kết nối trong $($Conn.File) thiếu Data Source." }
if ($Conn.Database -and $Conn.Database -ne $DbName) {
    throw "Chuỗi kết nối dùng Initial Catalog=$($Conn.Database), nhưng các file SQL cố định USE $DbName. Đổi Initial Catalog về $DbName."
}
$isLocalDb = $Server -match '^\(localdb\)\\'
$auth = if ($Conn.Integrated -or -not $Conn.User) { 'Windows Authentication' } else { "SQL Authentication ($($Conn.User))" }

Write-Host "  Cấu hình : $(Split-Path -Leaf $Conn.File)"
Write-Host "  Server   : $Server"
Write-Host "  Database : $DbName"
Write-Host "  Xác thực : $auth"

if (-not (Test-LocalServer $Server) -and -not $ChoPhepMayKhac) {
    throw "Server '$Server' không nằm trên máy này. Script XÓA database nên mặc định từ chối; thêm -ChoPhepMayKhac nếu chắc chắn đây là database demo."
}
if ($MatKhau.Length -lt 8) { throw 'Mật khẩu demo cần ít nhất 8 ký tự.' }

$script:SqlCmd = Get-SqlCmd $Conn

if (-not $GiuDatabase -and -not $Force) {
    $answer = Read-Host "Database $DbName trên $Server sẽ bị XÓA và tạo lại (mất mọi đơn/tài khoản đang có). Gõ Y để tiếp tục"
    if ($answer -notin @('y', 'Y')) { Remove-Item Env:SQLCMDPASSWORD -ErrorAction SilentlyContinue; Write-Host 'Đã hủy.'; exit 1 }
}

if ($isLocalDb) {
    Write-Step 'Khởi động LocalDB'
    $instance = $Server -replace '^\(localdb\)\\', ''
    $sqllocaldb = Get-Command sqllocaldb -ErrorAction SilentlyContinue
    if ($sqllocaldb) {
        $info = (& $sqllocaldb.Source info) -join "`n"
        if ($info -notmatch "(?m)^$([regex]::Escape($instance))\s*$") { & $sqllocaldb.Source create $instance | Out-Host }
        & $sqllocaldb.Source start $instance | Out-Host
    } else {
        Write-Host '  (không thấy sqllocaldb, giả định instance đã chạy)'
    }
}

Write-Step 'Kiểm tra kết nối'
Invoke-Sql -Query "SET NOCOUNT ON; SELECT CONCAT(N'  ', @@SERVERNAME, N' - SQL Server ', CONVERT(nvarchar(30), SERVERPROPERTY('ProductVersion')));" | Out-Host

if (-not $GiuDatabase) {
    Write-Step "Xóa database $DbName cũ"
    Invoke-Sql -Query @"
IF DB_ID(N'$DbName') IS NOT NULL
BEGIN
    ALTER DATABASE [$DbName] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE [$DbName];
    PRINT N'Đã xóa.';
END
ELSE PRINT N'Chưa có database, bỏ qua.';
"@ | Out-Host

    Write-Step "Tạo database $DbName mới"
    if ($ThuMucDuLieu) {
        $dataDir = [IO.Path]::GetFullPath($ThuMucDuLieu)
        New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
    } else {
        $dataDir = (Invoke-Sql -Query "SET NOCOUNT ON; SELECT CONVERT(nvarchar(260), SERVERPROPERTY('InstanceDefaultDataPath'));" |
            Where-Object { "$_".Trim() } | Select-Object -First 1).ToString().Trim()
    }
    $fileBase = $DbName
    # File .mdf mồ côi (database đã bị detach/xóa dở) làm CREATE DATABASE lỗi: đặt tên file khác thay vì xóa file của người dùng.
    if ((Test-Path (Join-Path $dataDir "$fileBase.mdf")) -or (Test-Path (Join-Path $dataDir "${fileBase}_log.ldf"))) {
        $fileBase = "{0}_{1:yyyyMMddHHmmss}" -f $DbName, (Get-Date)
        Write-Host "  Đã có file $DbName.mdf cũ không gắn với instance, dùng tên file $fileBase.mdf" -ForegroundColor Yellow
    }
    $mdf = (Join-Path $dataDir "$fileBase.mdf").Replace("'", "''")
    $ldf = (Join-Path $dataDir "${fileBase}_log.ldf").Replace("'", "''")
    Invoke-Sql -Query "CREATE DATABASE [$DbName] ON (NAME = N'$DbName', FILENAME = N'$mdf') LOG ON (NAME = N'${DbName}_log', FILENAME = N'$ldf');" | Out-Host
    Write-Host "  $mdf"
}

Write-Step "Chạy $($Migrations.Count) migration"
foreach ($m in $Migrations) {
    $path = Join-Path $DbDir $m
    if (-not (Test-Path $path)) { throw "Thiếu file $m" }
    Write-Host ("  {0,-38}" -f $m) -NoNewline
    [void](Invoke-Sql -File $path)
    Write-Host 'OK' -ForegroundColor Green
}

if (-not $BoQuaDemo) {
    Write-Step 'Băm mật khẩu bằng BCrypt.Net-Next (giống website) và tạo tài khoản demo'
    Get-BCryptType
    $sql = New-Object System.Text.StringBuilder
    [void]$sql.AppendLine('USE PetDream;')
    [void]$sql.AppendLine('SET NOCOUNT ON; SET XACT_ABORT ON;')
    [void]$sql.AppendLine('BEGIN TRANSACTION;')
    foreach ($a in $DemoAccounts) {
        $hash = [BCrypt.Net.BCrypt]::EnhancedHashPassword($MatKhau, 11)
        if (-not [BCrypt.Net.BCrypt]::EnhancedVerify($MatKhau, $hash)) { throw 'Kiểm tra lại hash BCrypt thất bại.' }
        $email = ConvertTo-SqlLiteral $a.Email
        $phone = "'" + $a.DienThoai + "'"
        $name = ConvertTo-SqlLiteral $a.HoTen
        $h = "'" + $hash + "'"
        [void]$sql.AppendLine(@"
IF NOT EXISTS (SELECT 1 FROM dbo.TAI_KHOAN WHERE Email = $email)
    EXEC dbo.sp_TaiKhoan_DangKy @HoTen = $name, @Email = $email, @DienThoai = $phone, @MatKhauBam = $h;
ELSE
    UPDATE dbo.TAI_KHOAN SET MatKhauBam = $h, HoatDong = 1, DaXoa = 0, PhienBanXacThuc = PhienBanXacThuc + 1
    WHERE Email = $email;
"@)
    }
    [void]$sql.AppendLine('COMMIT;')
    [void]$sql.AppendLine('GO')

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("petdream-accounts-" + [Guid]::NewGuid().ToString('N') + '.sql')
    try {
        [IO.File]::WriteAllText($tmp, $sql.ToString(), (New-Object System.Text.UTF8Encoding($false)))
        [void](Invoke-Sql -File $tmp)
    } finally {
        Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
    }
    Write-Host '  3 tài khoản OK' -ForegroundColor Green

    Write-Step 'Cấp quyền admin/staff và tạo đơn mẫu (database/demo/001_prepare_demo.sql)'
    [void](Invoke-Sql -File (Join-Path $DbDir 'demo\001_prepare_demo.sql'))
    Write-Host '  OK' -ForegroundColor Green
}

if ($XoaAnhTaiLen) {
    $uploads = Join-Path $WebDir 'App_Data\Uploads'
    if (Test-Path $uploads) {
        Write-Step 'Xóa ảnh admin đã tải lên (App_Data\Uploads)'
        Get-ChildItem -LiteralPath $uploads -Filter '*.png' -File | Remove-Item -Force
    }
}

Write-Step 'Kiểm tra'
Invoke-Sql -Database $DbName -Query @"
SET NOCOUNT ON;
SELECT CONCAT(N'  Loài: ', (SELECT COUNT(*) FROM dbo.LOAI),
              N' | Thú cưng: ', (SELECT COUNT(*) FROM dbo.THU_CUNG),
              N' | Ảnh: ', (SELECT COUNT(*) FROM dbo.ANH_THU_CUNG),
              N' | Tài khoản: ', (SELECT COUNT(*) FROM dbo.TAI_KHOAN),
              N' | Đơn hàng: ', (SELECT COUNT(*) FROM dbo.DON_HANG));
"@ | Out-Host

Write-Host "`nXong!" -ForegroundColor Green
if (-not $BoQuaDemo) {
    Write-Host '  Đăng nhập (email hoặc số điện thoại), mật khẩu chung: ' -NoNewline
    Write-Host $MatKhau -ForegroundColor Yellow
    Write-Host '    Admin : demo-admin@petdream.test  / 0810000011'
    Write-Host '    Staff : demo-staff@petdream.test  / 0810000012'
    Write-Host '    Khách : demo-khach@petdream.test  / 0810000010'
    Write-Host '  Nếu đang đăng nhập trên trình duyệt, hãy đăng xuất rồi đăng nhập lại.'
}
Remove-Item Env:SQLCMDPASSWORD -ErrorAction SilentlyContinue
