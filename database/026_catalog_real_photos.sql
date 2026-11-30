-- Chuyển 30 hồ sơ seed từ contact sheet AI sang ảnh chụp thật (Wikimedia Commons, xem docs/catalog-assets.md).
-- Chạy lại được. Chỉ đổi dòng ảnh còn trỏ tới dogs/cats/hamsters.png; ảnh admin tải lên được giữ nguyên.
USE PetDream;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRANSACTION;

DECLARE @Ma TABLE (Ma varchar(30) PRIMARY KEY);
INSERT @Ma (Ma)
SELECT CONCAT(p.TienTo, '-', RIGHT(CONCAT('00', n.So), 3))
FROM (VALUES ('CHO'), ('MEO'), ('HAMSTER')) AS p(TienTo)
CROSS JOIN (VALUES (1),(2),(3),(4),(5),(6),(7),(8),(9),(10)) AS n(So);

-- Ảnh chính (ThuTu 0): chỉ thay khi vẫn là ảnh sprite cũ.
UPDATE a
SET DuongDan = CONCAT(N'~/Images/pets/photos/', LOWER(t.Ma), N'-1.jpg'), OAnh = 0
FROM dbo.ANH_THU_CUNG AS a
JOIN dbo.THU_CUNG AS t ON t.Id = a.ThuCungId
JOIN @Ma AS m ON m.Ma = t.Ma
WHERE a.ThuTu = 0
  AND a.DuongDan IN (N'~/Images/pets/dogs.png', N'~/Images/pets/cats.png', N'~/Images/pets/hamsters.png');

-- Ảnh gallery (ThuTu 1): chỉ thêm cho hồ sơ seed đang dùng ảnh chụp mẫu và chưa có ảnh thứ hai.
INSERT dbo.ANH_THU_CUNG (ThuCungId, DuongDan, OAnh, ThuTu)
SELECT t.Id, CONCAT(N'~/Images/pets/photos/', LOWER(t.Ma), N'-2.jpg'), 0, 1
FROM dbo.THU_CUNG AS t
JOIN @Ma AS m ON m.Ma = t.Ma
JOIN dbo.ANH_THU_CUNG AS a0 ON a0.ThuCungId = t.Id AND a0.ThuTu = 0
WHERE a0.DuongDan = CONCAT(N'~/Images/pets/photos/', LOWER(t.Ma), N'-1.jpg')
  AND NOT EXISTS (SELECT 1 FROM dbo.ANH_THU_CUNG AS a1 WHERE a1.ThuCungId = t.Id AND a1.ThuTu = 1);

COMMIT;
SELECT COUNT(*) AS SoAnhChup FROM dbo.ANH_THU_CUNG WHERE DuongDan LIKE N'~/Images/pets/photos/%';
GO
