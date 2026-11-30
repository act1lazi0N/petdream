using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Web;
using System.Web.Hosting;
using System.Web.Script.Serialization;

public static class HienThiThuCung
{
    public static string H(object value) { return HttpUtility.HtmlEncode(Convert.ToString(value)); }
    public static string Gia(object value) { return Convert.ToDecimal(value).ToString("N0", CultureInfo.GetCultureInfo("vi-VN")) + " ₫"; }
    public static string GioiTinh(object value) { return Convert.ToString(value) == "D" ? "Đực" : "Cái"; }
    public static string Tuoi(object value)
    {
        DateTime ngaySinh = Convert.ToDateTime(value);
        DateTime homNay = DateTime.UtcNow.AddHours(7).Date;
        int thang = Math.Max(0, (homNay.Year - ngaySinh.Year) * 12 + homNay.Month - ngaySinh.Month - (homNay.Day < ngaySinh.Day ? 1 : 0));
        return thang < 1 ? "Dưới 1 tháng" : thang + " tháng";
    }
    public static string TrangThai(object value)
    {
        switch (Convert.ToString(value))
        {
            case "dang_ban": return "Đang tìm chủ";
            case "giu_cho": return "Đã được giữ chỗ";
            case "da_ban": return "Đã có mái ấm";
            default: return "Tạm ngừng giới thiệu";
        }
    }
    /// <summary>Ảnh chụp seed đi kèm source (Wikimedia Commons), chỉ nhận tên tệp an toàn.</summary>
    public static bool LaAnhChup(object duongDan)
    {
        return Regex.IsMatch(Convert.ToString(duongDan),
            @"\A~/Images/pets/photos/[a-z]+-[0-9]{3}-[0-9]\.jpg\z", RegexOptions.CultureInvariant);
    }

    /// <summary>Ảnh đi kèm source (ảnh chụp hoặc contact sheet cũ), không phải ảnh admin tải lên.</summary>
    public static bool LaAnhMau(object duongDan)
    {
        return LaAnhChup(duongDan) || Regex.IsMatch(Convert.ToString(duongDan),
            @"\A~/Images/pets/(dogs|cats|hamsters)\.png\z", RegexOptions.CultureInvariant);
    }

    private static Dictionary<string, Dictionary<string, object>> nguonAnh;
    private static readonly object khoaNguonAnh = new object();

    /// <summary>
    /// Chú thích HTML (đã encode) cho ảnh mẫu: tác giả, giấy phép và liên kết Commons lấy từ credits.json.
    /// </summary>
    public static string NguonAnh(object duongDan)
    {
        string path = Convert.ToString(duongDan);
        if (!LaAnhChup(path))
            return LaAnhMau(path) ? "Hình ảnh minh họa" : "";

        Dictionary<string, object> nguon;
        if (!DocNguonAnh().TryGetValue(VirtualPathUtility.GetFileName(path), out nguon))
            return "Ảnh minh họa giống loài · Wikimedia Commons";

        string trang = Convert.ToString(nguon["page"]);
        string lienKet = Regex.IsMatch(trang, @"\Ahttps://commons\.wikimedia\.org/wiki/[^\s""'<>]+\z")
            ? "<a href=\"" + HttpUtility.HtmlAttributeEncode(trang) + "\" target=\"_blank\" rel=\"noopener noreferrer\">Wikimedia Commons</a>"
            : "Wikimedia Commons";
        return "Ảnh minh họa giống loài: " + H(nguon["author"]) + " · " + H(nguon["license"]) + " · " + lienKet;
    }

    private static Dictionary<string, Dictionary<string, object>> DocNguonAnh()
    {
        if (nguonAnh != null)
            return nguonAnh;
        lock (khoaNguonAnh)
        {
            if (nguonAnh != null)
                return nguonAnh;
            var ketQua = new Dictionary<string, Dictionary<string, object>>(StringComparer.Ordinal);
            try
            {
                string tep = HostingEnvironment.MapPath("~/Images/pets/photos/credits.json");
                if (tep != null && File.Exists(tep))
                {
                    var ds = new JavaScriptSerializer().Deserialize<List<Dictionary<string, object>>>(
                        File.ReadAllText(tep, Encoding.UTF8));
                    foreach (var dong in ds)
                        if (dong.ContainsKey("file") && dong.ContainsKey("author") && dong.ContainsKey("license") && dong.ContainsKey("page"))
                            ketQua[Convert.ToString(dong["file"])] = dong;
                }
            }
            catch (IOException) { }
            catch (ArgumentException) { }
            catch (InvalidOperationException) { }
            nguonAnh = ketQua;
            return ketQua;
        }
    }

    public static string Anh(object duongDan, object oAnh)
    {
        string path = Convert.ToString(duongDan);
        Match upload = Regex.Match(path, @"\A~/App_Data/Uploads/([0-9a-f]{32})\.png\z");
        if (upload.Success)
        {
            string uploadUrl = VirtualPathUtility.ToAbsolute("~/AnhTaiLen.ashx") + "?ma=" + upload.Groups[1].Value;
            return "background-image:url('" + HttpUtility.HtmlAttributeEncode(uploadUrl)
                + "');background-size:cover;background-position:center";
        }
        if (LaAnhChup(path))
        {
            string photoUrl = VirtualPathUtility.ToAbsolute(path);
            return "background-image:url('" + HttpUtility.HtmlAttributeEncode(photoUrl)
                + "');background-size:cover;background-position:center";
        }
        if (!Regex.IsMatch(path, @"^~/Images/pets/(dogs|cats|hamsters)\.png$"))
            return "background-image:none";
        int o = oAnh == DBNull.Value ? 0 : Convert.ToInt32(oAnh);
        if (o < 0 || o > 9) o = 0;
        string url = VirtualPathUtility.ToAbsolute(path);
        return "background-image:url('" + HttpUtility.HtmlAttributeEncode(url) + "');background-position:" + (o % 5 * 25) + "% " + (o / 5 * 100) + "%";
    }
}
