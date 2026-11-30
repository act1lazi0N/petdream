<#
.SYNOPSIS
    Xóa và nạp lại toàn bộ database PetDream trên LocalDB bằng một lệnh.

.DESCRIPTION
    1. Khởi động (hoặc tạo) instance LocalDB.
    2. Xóa database PetDream cũ (ngắt mọi kết nối đang mở, kể cả IIS Express).
    3. Chạy toàn bộ migration trong database/ theo đúng thứ tự của database/README.md.
    4. Băm mật khẩu bằng chính BCrypt.Net-Next của website rồi tạo sẵn 3 tài khoản demo
       (khách, admin, staff) và chạy database/demo/001_prepare_demo.sql.

    Không cần đăng ký tay hay tự băm bcrypt nữa. Chỉ dùng cho LocalDB trên máy phát triển.

.EXAMPLE
    .\scripts\reset-database.ps1
.EXAMPLE
    .\scripts\reset-database.ps1 -Force -MatKhau 'MatKhauRieng@1'
.EXAMPLE
    .\scripts\reset-database.ps1 -GiuDatabase     # không xóa, chỉ chạy lại migration + seed
#>
[CmdletBinding()]
param(
    [string]$Server = '(localdb)\MSSQLLocalDB',
    [string]$MatKhau = 'PetDream@123',
    [switch]$Force,
    [switch]$GiuDatabase,
    [switch]$BoQuaDemo,
    [switch]$XoaAnhTaiLen,
    [string]$ThuMucDuLieu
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

function Get-SqlCmd {
    $cmd = Get-Command sqlcmd -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw 'Không tìm thấy sqlcmd. Cài "SQL Server Command Line Utilities" (đi kèm SSMS/Visual Studio) hoặc: winget install Microsoft.Sqlcmd'
    }
    $help = (& $cmd.Source '-?' 2>&1 | Out-String)
    # sqlcmd 18+ / go-sqlcmd mặc định bắt buộc mã hóa; LocalDB không hỗ trợ TLS nên tắt bắt buộc.
    $extra = @()
    if ($help -match 's\|m\|o' -or $help -match '--encrypt-connection') { $extra += '-No' }
    return @{ Path = $cmd.Source; Extra = $extra }
}

function Invoke-Sql {
    param([string]$File, [string]$Query, [string]$Database = 'master')
    $sqlArgs = @('-S', $Server, '-E', '-d', $Database, '-b', '-I', '-f', '65001', '-h', '-1', '-W') + $script:SqlCmd.Extra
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
Write-Host 'PetDream - nạp lại database' -ForegroundColor Cyan
Write-Host "  Server   : $Server"
Write-Host "  Database : $DbName"

if ($Server -notmatch '^\(localdb\)\\') {
    throw 'Script chỉ dành cho LocalDB trên máy phát triển. Không chạy lên SQL Server dùng chung.'
}
if ($MatKhau.Length -lt 8) { throw 'Mật khẩu demo cần ít nhất 8 ký tự.' }

$script:SqlCmd = Get-SqlCmd

if (-not $GiuDatabase -and -not $Force) {
    $answer = Read-Host "Database $DbName trên $Server sẽ bị XÓA và tạo lại (mất mọi đơn/tài khoản đang có). Gõ Y để tiếp tục"
    if ($answer -notin @('y', 'Y')) { Write-Host 'Đã hủy.'; exit 1 }
}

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
