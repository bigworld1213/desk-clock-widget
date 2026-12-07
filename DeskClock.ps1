#Requires -Version 5.1
<#
    桌面世界时钟 DeskClock.ps1
    输入国家名 / 城市别名 -> 显示该地当前时间（自动处理夏令时）
    零安装：Windows 自带 .NET + WPF 即可运行
#>
param(
    [switch]$SelfTest,
    [switch]$Close,
    [string]$Preview = '',
    [string]$PreviewPicker = '',
    [string]$PreviewZone = ''
)

$ErrorActionPreference = 'Stop'

# ============================================================
#  0. 关闭模式：给窗口发 WM_CLOSE，让它正常保存位置后退出
# ============================================================
if ($Close) {
    Add-Type -TypeDefinition @'
using System;using System.Runtime.InteropServices;using System.Text;
public class DeskClockCloser {
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
  delegate bool EnumProc(IntPtr h, IntPtr l);
  public static string Title = "";
  public static int CloseAll() {
    int n = 0;
    EnumWindows((h,l) => {
      var sb = new StringBuilder(256); GetWindowText(h, sb, 256);
      if (sb.ToString() == Title) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); n++; }
      return true; }, IntPtr.Zero);
    return n;
  }
}
'@
    [DeskClockCloser]::Title = '世界时钟'
    $n = [DeskClockCloser]::CloseAll()
    if ($n -eq 0) {
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^(powershell|pwsh)\.exe$' -and $_.CommandLine -like '*DeskClock.ps1*' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
    exit 0
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

try {
    Add-Type -Namespace Native -Name DpiHelper -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction Stop
    [void][Native.DpiHelper]::SetProcessDPIAware()
} catch { }

# ============================================================
#  亚克力毛玻璃（Win10 1803+ / Win11 通用）
#  SetWindowCompositionAttribute + ACCENT_ENABLE_ACRYLICBLURBEHIND
# ============================================================
$script:AcrylicReady = $false
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public class AcrylicHelper {
    [StructLayout(LayoutKind.Sequential)]
    struct AccentPolicy {
        public int AccentState;
        public int AccentFlags;
        public int GradientColor;
        public int AnimationId;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WindowCompositionAttributeData {
        public int Attribute;
        public IntPtr Data;
        public int SizeOfData;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int L; public int T; public int R; public int B; }

    [DllImport("user32.dll")]
    static extern int SetWindowCompositionAttribute(IntPtr hwnd, ref WindowCompositionAttributeData data);

    [DllImport("user32.dll")]
    static extern bool GetWindowRect(IntPtr hwnd, out RECT r);

    [DllImport("user32.dll")]
    static extern int SetWindowRgn(IntPtr hwnd, IntPtr hRgn, bool redraw);

    [DllImport("gdi32.dll")]
    static extern IntPtr CreateRoundRectRgn(int x1, int y1, int x2, int y2, int w, int h);

    static bool Apply(IntPtr hwnd, int state, int flags, int color) {
        var accent = new AccentPolicy();
        accent.AccentState = state;
        accent.AccentFlags = flags;
        accent.GradientColor = color;
        int size = Marshal.SizeOf(accent);
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(accent, ptr, false);
            var data = new WindowCompositionAttributeData();
            data.Attribute = 19;
            data.Data = ptr;
            data.SizeOfData = size;
            return SetWindowCompositionAttribute(hwnd, ref data) != 0;
        } finally {
            Marshal.FreeHGlobal(ptr);
        }
    }

    // 玻璃底色：a 透明度，r/g/b 为色调
    // Win10 19045 实测：state=4（Acrylic）只出黑块，state=3（BlurBehind）才是真模糊
    public static bool EnableAcrylic(IntPtr hwnd, byte a, byte r, byte g, byte b) {
        int color = (a << 24) | (b << 16) | (g << 8) | r;
        return Apply(hwnd, 3, 2, color);
    }

    public static bool Disable(IntPtr hwnd) {
        return Apply(hwnd, 0, 0, 0);
    }

    public static int WindowWidthPx(IntPtr hwnd) {
        RECT r;
        if (!GetWindowRect(hwnd, out r)) { return 0; }
        return r.R - r.L;
    }

    // 把矩形窗口裁成圆角（Win10 没有 DWM 圆角接口，只能自绘区域）
    public static bool RoundCorners(IntPtr hwnd, int radiusPx) {
        RECT r;
        if (!GetWindowRect(hwnd, out r)) { return false; }
        int w = r.R - r.L;
        int h = r.B - r.T;
        IntPtr rgn = CreateRoundRectRgn(0, 0, w + 1, h + 1, radiusPx * 2, radiusPx * 2);
        return SetWindowRgn(hwnd, rgn, true) != 0;
    }

    public static bool ClearClip(IntPtr hwnd) {
        return SetWindowRgn(hwnd, IntPtr.Zero, true) != 0;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [DllImport("user32.dll")]
    static extern bool GetCursorPos(out POINT p);

    // 打包成 long：高 32 位 X，低 32 位 Y
    public static long Cursor() {
        POINT p;
        if (!GetCursorPos(out p)) { return 0; }
        return ((long)p.X << 32) | (long)(uint)p.Y;
    }
}
'@ -ErrorAction Stop
    $script:AcrylicReady = $true
} catch {
    $script:AcrylicReady = $false
}

# ============================================================
#  1. 时区兜底表（个别老系统缺少某些时区 ID 时自动降级）
# ============================================================
$script:ZoneFallback = @{
    'Ulaanbaatar Standard Time'       = 'China Standard Time'
    'Belarus Standard Time'           = 'Russian Standard Time'
    'Morocco Standard Time'           = 'W. Europe Standard Time'
    'Mauritius Standard Time'         = 'Arabian Standard Time'
    'Jordan Standard Time'            = 'Arab Standard Time'
    'Venezuela Standard Time'         = 'SA Western Standard Time'
    'Paraguay Standard Time'          = 'SA Western Standard Time'
    'Cuba Standard Time'              = 'Eastern Standard Time'
    'Fiji Standard Time'              = 'New Zealand Standard Time'
    'Central Standard Time (Mexico)'  = 'Central Standard Time'
    'Central Brazilian Standard Time' = 'SA Western Standard Time'
    'Montevideo Standard Time'        = 'Argentina Standard Time'
    'Atlantic Standard Time'          = 'Atlantic Standard Time'
    'West Bank Standard Time'         = 'Israel Standard Time'
    'Georgian Standard Time'          = 'Caucasus Standard Time'
}

# ============================================================
#  2. 国家 / 城市 -> 时区 映射表
#     Names 里放中文名、英文名和常见别名，用于模糊匹配
# ============================================================
$script:CountryTable = @(
    # ---------- 东亚 ----------
    @{ Names = @('中国', 'china', 'cn', 'prc', 'mainland', '中国大陆', '大陆'); ZoneList = @(
            @{ City = '北京'; Id = 'China Standard Time'; Alias = @('beijing') },
            @{ City = '上海'; Id = 'China Standard Time'; Alias = @('shanghai') },
            @{ City = '深圳'; Id = 'China Standard Time'; Alias = @('shenzhen') },
            @{ City = '广州'; Id = 'China Standard Time'; Alias = @('guangzhou') },
            @{ City = '成都'; Id = 'China Standard Time'; Alias = @('chengdu') },
            @{ City = '杭州'; Id = 'China Standard Time'; Alias = @('hangzhou') }) }
    @{ Names = @('香港', 'hongkong', 'hong kong', 'hk'); ZoneList = @(@{ City = '香港'; Id = 'China Standard Time' }) }
    @{ Names = @('澳门', 'macau', 'macao'); ZoneList = @(@{ City = '澳门'; Id = 'China Standard Time' }) }
    @{ Names = @('台湾', 'taiwan', 'tw', '台北'); ZoneList = @(@{ City = '台北'; Id = 'Taipei Standard Time' }) }
    @{ Names = @('日本', 'japan', 'jp'); ZoneList = @(
            @{ City = '东京'; Id = 'Tokyo Standard Time'; Alias = @('tokyo', '東京') },
            @{ City = '大阪'; Id = 'Tokyo Standard Time'; Alias = @('osaka') },
            @{ City = '名古屋'; Id = 'Tokyo Standard Time'; Alias = @('nagoya') },
            @{ City = '札幌'; Id = 'Tokyo Standard Time'; Alias = @('sapporo') }) }
    @{ Names = @('韩国', 'south korea', 'korea', 'kr'); ZoneList = @(
            @{ City = '首尔'; Id = 'Korea Standard Time'; Alias = @('seoul', '汉城') },
            @{ City = '釜山'; Id = 'Korea Standard Time'; Alias = @('busan') }) }
    @{ Names = @('朝鲜', 'north korea', 'dprk', '平壤'); ZoneList = @(@{ City = '平壤'; Id = 'Korea Standard Time' }) }
    @{ Names = @('蒙古', 'mongolia', '乌兰巴托'); ZoneList = @(@{ City = '乌兰巴托'; Id = 'Ulaanbaatar Standard Time' }) }

    # ---------- 南亚 / 东南亚 ----------
    @{ Names = @('印度', 'india', 'in'); ZoneList = @(
            @{ City = '新德里'; Id = 'India Standard Time'; Alias = @('delhi', 'newdelhi') },
            @{ City = '孟买'; Id = 'India Standard Time'; Alias = @('mumbai', 'bombay') }) }
    @{ Names = @('巴基斯坦', 'pakistan', 'pk', '卡拉奇'); ZoneList = @(@{ City = '卡拉奇'; Id = 'Pakistan Standard Time' }) }
    @{ Names = @('孟加拉', '孟加拉国', 'bangladesh', 'bd'); ZoneList = @(@{ City = '达卡'; Id = 'Bangladesh Standard Time' }) }
    @{ Names = @('尼泊尔', 'nepal', '加德满都'); ZoneList = @(@{ City = '加德满都'; Id = 'Nepal Standard Time' }) }
    @{ Names = @('斯里兰卡', 'sri lanka', 'lk'); ZoneList = @(@{ City = '科伦坡'; Id = 'Sri Lanka Standard Time' }) }
    @{ Names = @('缅甸', 'myanmar', 'burma', '仰光'); ZoneList = @(@{ City = '仰光'; Id = 'Myanmar Standard Time' }) }
    @{ Names = @('泰国', 'thailand', 'th'); ZoneList = @(@{ City = '曼谷'; Id = 'SE Asia Standard Time'; Alias = @('bangkok') }) }
    @{ Names = @('越南', 'vietnam', 'vn'); ZoneList = @(
            @{ City = '河内'; Id = 'SE Asia Standard Time'; Alias = @('hanoi') },
            @{ City = '胡志明'; Id = 'SE Asia Standard Time'; Alias = @('hochiminh', 'saigon', '胡志明市') }) }
    @{ Names = @('柬埔寨', 'cambodia', '金边'); ZoneList = @(@{ City = '金边'; Id = 'SE Asia Standard Time' }) }
    @{ Names = @('老挝', 'laos', '万象'); ZoneList = @(@{ City = '万象'; Id = 'SE Asia Standard Time' }) }
    @{ Names = @('印尼', '印度尼西亚', 'indonesia', 'id'); ZoneList = @(
            @{ City = '雅加达'; Id = 'SE Asia Standard Time' },
            @{ City = '巴厘岛'; Id = 'Singapore Standard Time' },
            @{ City = '查亚普拉'; Id = 'Tokyo Standard Time' }) }
    @{ Names = @('新加坡', 'singapore', 'sg'); ZoneList = @(@{ City = '新加坡'; Id = 'Singapore Standard Time' }) }
    @{ Names = @('马来西亚', 'malaysia', 'my', '吉隆坡'); ZoneList = @(@{ City = '吉隆坡'; Id = 'Singapore Standard Time' }) }
    @{ Names = @('菲律宾', 'philippines', 'ph', '马尼拉'); ZoneList = @(@{ City = '马尼拉'; Id = 'Singapore Standard Time' }) }
    @{ Names = @('文莱', 'brunei'); ZoneList = @(@{ City = '斯里巴加湾'; Id = 'Singapore Standard Time' }) }

    # ---------- 中亚 / 中东 ----------
    @{ Names = @('哈萨克斯坦', 'kazakhstan', '阿拉木图'); ZoneList = @(@{ City = '阿拉木图'; Id = 'Central Asia Standard Time' }) }
    @{ Names = @('乌兹别克斯坦', 'uzbekistan', '塔什干'); ZoneList = @(@{ City = '塔什干'; Id = 'West Asia Standard Time' }) }
    @{ Names = @('吉尔吉斯斯坦', 'kyrgyzstan'); ZoneList = @(@{ City = '比什凯克'; Id = 'Central Asia Standard Time' }) }
    @{ Names = @('阿富汗', 'afghanistan', '喀布尔'); ZoneList = @(@{ City = '喀布尔'; Id = 'Afghanistan Standard Time' }) }
    @{ Names = @('伊朗', 'iran', '德黑兰'); ZoneList = @(@{ City = '德黑兰'; Id = 'Iran Standard Time' }) }
    @{ Names = @('伊拉克', 'iraq', 'baghdad', '巴格达'); ZoneList = @(@{ City = '巴格达'; Id = 'Arabic Standard Time' }) }
    @{ Names = @('沙特', '沙特阿拉伯', 'saudi', 'riyadh', '利雅得'); ZoneList = @(@{ City = '利雅得'; Id = 'Arab Standard Time' }) }
    @{ Names = @('阿联酋', 'uae', 'emirates'); ZoneList = @(
            @{ City = '迪拜'; Id = 'Arabian Standard Time'; Alias = @('dubai') },
            @{ City = '阿布扎比'; Id = 'Arabian Standard Time'; Alias = @('abudhabi') }) }
    @{ Names = @('卡塔尔', 'qatar', '多哈'); ZoneList = @(@{ City = '多哈'; Id = 'Arab Standard Time' }) }
    @{ Names = @('科威特', 'kuwait'); ZoneList = @(@{ City = '科威特城'; Id = 'Arab Standard Time' }) }
    @{ Names = @('巴林', 'bahrain'); ZoneList = @(@{ City = '麦纳麦'; Id = 'Arab Standard Time' }) }
    @{ Names = @('阿曼', 'oman', '马斯喀特'); ZoneList = @(@{ City = '马斯喀特'; Id = 'Arabian Standard Time' }) }
    @{ Names = @('以色列', 'israel', '特拉维夫', '耶路撒冷'); ZoneList = @(@{ City = '特拉维夫'; Id = 'Israel Standard Time' }) }
    @{ Names = @('约旦', 'jordan', '安曼'); ZoneList = @(@{ City = '安曼'; Id = 'Jordan Standard Time' }) }
    @{ Names = @('黎巴嫩', 'lebanon', '贝鲁特'); ZoneList = @(@{ City = '贝鲁特'; Id = 'Middle East Standard Time' }) }
    @{ Names = @('叙利亚', 'syria', '大马士革'); ZoneList = @(@{ City = '大马士革'; Id = 'Arab Standard Time' }) }
    @{ Names = @('土耳其', 'turkey', 'tr', '伊斯坦布尔'); ZoneList = @(@{ City = '伊斯坦布尔'; Id = 'Turkey Standard Time' }) }

    # ---------- 欧洲 ----------
    @{ Names = @('俄罗斯', 'russia', 'ru'); ZoneList = @(
            @{ City = '莫斯科'; Id = 'Russian Standard Time'; Alias = @('moscow') },
            @{ City = '圣彼得堡'; Id = 'Russian Standard Time'; Alias = @('saintpetersburg', 'stpetersburg') },
            @{ City = '叶卡捷琳堡'; Id = 'Ekaterinburg Standard Time'; Alias = @('yekaterinburg') },
            @{ City = '新西伯利亚'; Id = 'N. Central Asia Standard Time'; Alias = @('novosibirsk') },
            @{ City = '符拉迪沃斯托克'; Id = 'Vladivostok Standard Time'; Alias = @('vladivostok', '海参崴') }) }
    @{ Names = @('乌克兰', 'ukraine', '基辅'); ZoneList = @(@{ City = '基辅'; Id = 'FLE Standard Time' }) }
    @{ Names = @('白俄罗斯', 'belarus', '明斯克'); ZoneList = @(@{ City = '明斯克'; Id = 'Belarus Standard Time' }) }
    @{ Names = @('英国', 'uk', 'britain', 'england', 'united kingdom'); ZoneList = @(
            @{ City = '伦敦'; Id = 'GMT Standard Time'; Alias = @('london') },
            @{ City = '曼彻斯特'; Id = 'GMT Standard Time'; Alias = @('manchester') },
            @{ City = '爱丁堡'; Id = 'GMT Standard Time'; Alias = @('edinburgh') }) }
    @{ Names = @('爱尔兰', 'ireland', '都柏林'); ZoneList = @(@{ City = '都柏林'; Id = 'GMT Standard Time' }) }
    @{ Names = @('葡萄牙', 'portugal', '里斯本'); ZoneList = @(@{ City = '里斯本'; Id = 'GMT Standard Time' }) }
    @{ Names = @('冰岛', 'iceland', '雷克雅未克'); ZoneList = @(@{ City = '雷克雅未克'; Id = 'UTC' }) }
    @{ Names = @('德国', 'germany', 'de'); ZoneList = @(
            @{ City = '柏林'; Id = 'W. Europe Standard Time'; Alias = @('berlin') },
            @{ City = '慕尼黑'; Id = 'W. Europe Standard Time'; Alias = @('munich') },
            @{ City = '法兰克福'; Id = 'W. Europe Standard Time'; Alias = @('frankfurt') },
            @{ City = '汉堡'; Id = 'W. Europe Standard Time'; Alias = @('hamburg') }) }
    @{ Names = @('法国', 'france', 'fr'); ZoneList = @(
            @{ City = '巴黎'; Id = 'Romance Standard Time'; Alias = @('paris') },
            @{ City = '里昂'; Id = 'Romance Standard Time'; Alias = @('lyon') }) }
    @{ Names = @('意大利', 'italy'); ZoneList = @(
            @{ City = '罗马'; Id = 'W. Europe Standard Time'; Alias = @('rome', 'roma') },
            @{ City = '米兰'; Id = 'W. Europe Standard Time'; Alias = @('milan') }) }
    @{ Names = @('西班牙', 'spain'); ZoneList = @(
            @{ City = '马德里'; Id = 'Romance Standard Time'; Alias = @('madrid') },
            @{ City = '巴塞罗那'; Id = 'Romance Standard Time'; Alias = @('barcelona') }) }
    @{ Names = @('荷兰', 'netherlands', 'holland', '阿姆斯特丹'); ZoneList = @(@{ City = '阿姆斯特丹'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('比利时', 'belgium', '布鲁塞尔'); ZoneList = @(@{ City = '布鲁塞尔'; Id = 'Romance Standard Time' }) }
    @{ Names = @('瑞士', 'switzerland', '苏黎世', '日内瓦'); ZoneList = @(@{ City = '苏黎世'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('奥地利', 'austria', '维也纳'); ZoneList = @(@{ City = '维也纳'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('瑞典', 'sweden', '斯德哥尔摩'); ZoneList = @(@{ City = '斯德哥尔摩'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('挪威', 'norway', '奥斯陆'); ZoneList = @(@{ City = '奥斯陆'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('丹麦', 'denmark', '哥本哈根'); ZoneList = @(@{ City = '哥本哈根'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('芬兰', 'finland', '赫尔辛基'); ZoneList = @(@{ City = '赫尔辛基'; Id = 'FLE Standard Time' }) }
    @{ Names = @('波兰', 'poland', '华沙'); ZoneList = @(@{ City = '华沙'; Id = 'Central European Standard Time' }) }
    @{ Names = @('捷克', 'czech', '布拉格'); ZoneList = @(@{ City = '布拉格'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('斯洛伐克', 'slovakia'); ZoneList = @(@{ City = '布拉迪斯拉发'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('匈牙利', 'hungary', '布达佩斯'); ZoneList = @(@{ City = '布达佩斯'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('塞尔维亚', 'serbia', '贝尔格莱德'); ZoneList = @(@{ City = '贝尔格莱德'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('克罗地亚', 'croatia', '萨格勒布'); ZoneList = @(@{ City = '萨格勒布'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('希腊', 'greece', '雅典'); ZoneList = @(@{ City = '雅典'; Id = 'GTB Standard Time' }) }
    @{ Names = @('罗马尼亚', 'romania', '布加勒斯特'); ZoneList = @(@{ City = '布加勒斯特'; Id = 'GTB Standard Time' }) }
    @{ Names = @('保加利亚', 'bulgaria', '索非亚'); ZoneList = @(@{ City = '索非亚'; Id = 'FLE Standard Time' }) }

    # ---------- 北美 ----------
    @{ Names = @('美国', 'usa', 'us', 'america', 'united states'); ZoneList = @(
            @{ City = '纽约'; Id = 'Eastern Standard Time'; Alias = @('new york', 'newyork', 'nyc') },
            @{ City = '华盛顿'; Id = 'Eastern Standard Time'; Alias = @('washington', 'washingtondc', 'dc') },
            @{ City = '波士顿'; Id = 'Eastern Standard Time'; Alias = @('boston') },
            @{ City = '迈阿密'; Id = 'Eastern Standard Time'; Alias = @('miami') },
            @{ City = '亚特兰大'; Id = 'Eastern Standard Time'; Alias = @('atlanta') },
            @{ City = '芝加哥'; Id = 'Central Standard Time'; Alias = @('chicago') },
            @{ City = '休斯顿'; Id = 'Central Standard Time'; Alias = @('houston') },
            @{ City = '达拉斯'; Id = 'Central Standard Time'; Alias = @('dallas') },
            @{ City = '丹佛'; Id = 'Mountain Standard Time'; Alias = @('denver') },
            @{ City = '凤凰城'; Id = 'US Mountain Standard Time'; Alias = @('phoenix') },
            @{ City = '洛杉矶'; Id = 'Pacific Standard Time'; Alias = @('los angeles', 'losangeles', 'la') },
            @{ City = '旧金山'; Id = 'Pacific Standard Time'; Alias = @('san francisco', 'sanfrancisco', 'sf', '三藩市') },
            @{ City = '西雅图'; Id = 'Pacific Standard Time'; Alias = @('seattle') },
            @{ City = '拉斯维加斯'; Id = 'Pacific Standard Time'; Alias = @('las vegas', 'lasvegas', 'vegas') },
            @{ City = '安克雷奇'; Id = 'Alaskan Standard Time'; Alias = @('anchorage') },
            @{ City = '檀香山'; Id = 'Hawaiian Standard Time'; Alias = @('honolulu', 'hawaii', '夏威夷') }) }
    @{ Names = @('加拿大', 'canada', 'ca'); ZoneList = @(
            @{ City = '多伦多'; Id = 'Eastern Standard Time'; Alias = @('toronto') },
            @{ City = '蒙特利尔'; Id = 'Eastern Standard Time'; Alias = @('montreal') },
            @{ City = '渥太华'; Id = 'Eastern Standard Time'; Alias = @('ottawa') },
            @{ City = '温尼伯'; Id = 'Central Standard Time'; Alias = @('winnipeg') },
            @{ City = '卡尔加里'; Id = 'Mountain Standard Time'; Alias = @('calgary') },
            @{ City = '温哥华'; Id = 'Pacific Standard Time'; Alias = @('vancouver') },
            @{ City = '哈利法克斯'; Id = 'Atlantic Standard Time'; Alias = @('halifax') }) }
    @{ Names = @('墨西哥', 'mexico'); ZoneList = @(@{ City = '墨西哥城'; Id = 'Central Standard Time (Mexico)' }) }
    @{ Names = @('古巴', 'cuba', '哈瓦那'); ZoneList = @(@{ City = '哈瓦那'; Id = 'Cuba Standard Time' }) }
    @{ Names = @('巴拿马', 'panama'); ZoneList = @(@{ City = '巴拿马城'; Id = 'SA Pacific Standard Time' }) }
    @{ Names = @('危地马拉', 'guatemala'); ZoneList = @(@{ City = '危地马拉城'; Id = 'Central America Standard Time' }) }
    @{ Names = @('哥斯达黎加', 'costa rica'); ZoneList = @(@{ City = '圣何塞'; Id = 'Central America Standard Time' }) }
    @{ Names = @('牙买加', 'jamaica'); ZoneList = @(@{ City = '金斯敦'; Id = 'SA Pacific Standard Time' }) }

    # ---------- 南美 ----------
    @{ Names = @('巴西', 'brazil', 'br'); ZoneList = @(
            @{ City = '圣保罗'; Id = 'E. South America Standard Time' },
            @{ City = '马瑙斯'; Id = 'Central Brazilian Standard Time' }) }
    @{ Names = @('阿根廷', 'argentina', '布宜诺斯艾利斯'); ZoneList = @(@{ City = '布宜诺斯艾利斯'; Id = 'Argentina Standard Time' }) }
    @{ Names = @('智利', 'chile', '圣地亚哥'); ZoneList = @(@{ City = '圣地亚哥'; Id = 'Pacific SA Standard Time' }) }
    @{ Names = @('秘鲁', 'peru', '利马'); ZoneList = @(@{ City = '利马'; Id = 'SA Pacific Standard Time' }) }
    @{ Names = @('哥伦比亚', 'colombia', '波哥大'); ZoneList = @(@{ City = '波哥大'; Id = 'SA Pacific Standard Time' }) }
    @{ Names = @('厄瓜多尔', 'ecuador', '基多'); ZoneList = @(@{ City = '基多'; Id = 'SA Pacific Standard Time' }) }
    @{ Names = @('委内瑞拉', 'venezuela', '加拉加斯'); ZoneList = @(@{ City = '加拉加斯'; Id = 'Venezuela Standard Time' }) }
    @{ Names = @('玻利维亚', 'bolivia'); ZoneList = @(@{ City = '拉巴斯'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('巴拉圭', 'paraguay'); ZoneList = @(@{ City = '亚松森'; Id = 'Paraguay Standard Time' }) }
    @{ Names = @('乌拉圭', 'uruguay', '蒙得维的亚'); ZoneList = @(@{ City = '蒙得维的亚'; Id = 'Montevideo Standard Time' }) }

    # ---------- 大洋洲 ----------
    @{ Names = @('澳大利亚', 'australia', 'au'); ZoneList = @(
            @{ City = '悉尼'; Id = 'AUS Eastern Standard Time'; Alias = @('sydney') },
            @{ City = '墨尔本'; Id = 'AUS Eastern Standard Time'; Alias = @('melbourne') },
            @{ City = '堪培拉'; Id = 'AUS Eastern Standard Time'; Alias = @('canberra') },
            @{ City = '布里斯班'; Id = 'E. Australia Standard Time'; Alias = @('brisbane') },
            @{ City = '阿德莱德'; Id = 'Cen. Australia Standard Time'; Alias = @('adelaide') },
            @{ City = '达尔文'; Id = 'AUS Central Standard Time'; Alias = @('darwin') },
            @{ City = '珀斯'; Id = 'W. Australia Standard Time'; Alias = @('perth') }) }
    @{ Names = @('新西兰', 'new zealand', 'nz', '奥克兰'); ZoneList = @(@{ City = '奥克兰'; Id = 'New Zealand Standard Time' }) }
    @{ Names = @('斐济', 'fiji'); ZoneList = @(@{ City = '苏瓦'; Id = 'Fiji Standard Time' }) }

    # ---------- 非洲 ----------
    @{ Names = @('南非', 'south africa', '约翰内斯堡'); ZoneList = @(@{ City = '约翰内斯堡'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('埃及', 'egypt', '开罗'); ZoneList = @(@{ City = '开罗'; Id = 'Egypt Standard Time' }) }
    @{ Names = @('尼日利亚', 'nigeria', '拉各斯'); ZoneList = @(@{ City = '拉各斯'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('肯尼亚', 'kenya', '内罗毕'); ZoneList = @(@{ City = '内罗毕'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('埃塞俄比亚', 'ethiopia'); ZoneList = @(@{ City = '亚的斯亚贝巴'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('坦桑尼亚', 'tanzania'); ZoneList = @(@{ City = '达累斯萨拉姆'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('马达加斯加', 'madagascar'); ZoneList = @(@{ City = '塔那那利佛'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('毛里求斯', 'mauritius'); ZoneList = @(@{ City = '路易港'; Id = 'Mauritius Standard Time' }) }
    @{ Names = @('摩洛哥', 'morocco', '卡萨布兰卡'); ZoneList = @(@{ City = '卡萨布兰卡'; Id = 'Morocco Standard Time' }) }
    @{ Names = @('阿尔及利亚', 'algeria', '阿尔及尔'); ZoneList = @(@{ City = '阿尔及尔'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('突尼斯', 'tunisia'); ZoneList = @(@{ City = '突尼斯'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('加纳', 'ghana', '阿克拉'); ZoneList = @(@{ City = '阿克拉'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('科特迪瓦', 'ivory coast'); ZoneList = @(@{ City = '阿比让'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('塞内加尔', 'senegal', '达喀尔'); ZoneList = @(@{ City = '达喀尔'; Id = 'Greenwich Standard Time' }) }

    # ---------- 西非 / 中非（UTC+0、UTC+1） ----------
    @{ Names = @('马里', 'mali', '巴马科'); ZoneList = @(@{ City = '巴马科'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('布基纳法索', 'burkina faso', 'burkina'); ZoneList = @(@{ City = '瓦加杜古'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('几内亚', 'guinea', '科纳克里'); ZoneList = @(@{ City = '科纳克里'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('塞拉利昂', 'sierra leone'); ZoneList = @(@{ City = '弗里敦'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('利比里亚', 'liberia'); ZoneList = @(@{ City = '蒙罗维亚'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('冈比亚', 'gambia'); ZoneList = @(@{ City = '班珠尔'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('毛里塔尼亚', 'mauritania'); ZoneList = @(@{ City = '努瓦克肖特'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('多哥', 'togo'); ZoneList = @(@{ City = '洛美'; Id = 'Greenwich Standard Time' }) }
    @{ Names = @('尼日尔', 'niger', '尼亚美'); ZoneList = @(@{ City = '尼亚美'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('贝宁', 'benin'); ZoneList = @(@{ City = '波多诺伏'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('喀麦隆', 'cameroon'); ZoneList = @(@{ City = '雅温得'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('乍得', 'chad'); ZoneList = @(@{ City = '恩贾梅纳'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('中非', '中非共和国', 'central african'); ZoneList = @(@{ City = '班吉'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('加蓬', 'gabon'); ZoneList = @(@{ City = '利伯维尔'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('刚果布', '刚果（布）', 'congo', '布拉柴维尔'); ZoneList = @(@{ City = '布拉柴维尔'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('刚果金', '刚果（金）', 'drc', '金沙萨'); ZoneList = @(@{ City = '金沙萨'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('赤道几内亚', 'equatorial guinea'); ZoneList = @(@{ City = '马拉博'; Id = 'W. Central Africa Standard Time' }) }
    @{ Names = @('安哥拉', 'angola', '罗安达'); ZoneList = @(@{ City = '罗安达'; Id = 'W. Central Africa Standard Time' }) }

    # ---------- 南部 / 东部非洲（UTC+2、UTC+3） ----------
    @{ Names = @('纳米比亚', 'namibia'); ZoneList = @(@{ City = '温得和克'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('博茨瓦纳', 'botswana'); ZoneList = @(@{ City = '哈博罗内'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('津巴布韦', 'zimbabwe'); ZoneList = @(@{ City = '哈拉雷'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('赞比亚', 'zambia'); ZoneList = @(@{ City = '卢萨卡'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('莫桑比克', 'mozambique'); ZoneList = @(@{ City = '马普托'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('马拉维', 'malawi'); ZoneList = @(@{ City = '利隆圭'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('卢旺达', 'rwanda'); ZoneList = @(@{ City = '基加利'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('布隆迪', 'burundi'); ZoneList = @(@{ City = '布琼布拉'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('苏丹', 'sudan', '喀土穆'); ZoneList = @(@{ City = '喀土穆'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('利比亚', 'libya', '的黎波里'); ZoneList = @(@{ City = '的黎波里'; Id = 'South Africa Standard Time' }) }
    @{ Names = @('乌干达', 'uganda'); ZoneList = @(@{ City = '坎帕拉'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('索马里', 'somalia'); ZoneList = @(@{ City = '摩加迪沙'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('南苏丹', 'south sudan'); ZoneList = @(@{ City = '朱巴'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('吉布提', 'djibouti'); ZoneList = @(@{ City = '吉布提'; Id = 'E. Africa Standard Time' }) }
    @{ Names = @('厄立特里亚', 'eritrea'); ZoneList = @(@{ City = '阿斯马拉'; Id = 'E. Africa Standard Time' }) }

    # ---------- 中东 / 高加索 ----------
    @{ Names = @('也门', 'yemen'); ZoneList = @(@{ City = '萨那'; Id = 'Arab Standard Time' }) }
    @{ Names = @('巴勒斯坦', 'palestine', '加沙'); ZoneList = @(@{ City = '拉马拉'; Id = 'West Bank Standard Time' }) }
    @{ Names = @('阿塞拜疆', 'azerbaijan', '巴库'); ZoneList = @(@{ City = '巴库'; Id = 'Azerbaijan Standard Time' }) }
    @{ Names = @('格鲁吉亚', 'georgia', '第比利斯'); ZoneList = @(@{ City = '第比利斯'; Id = 'Georgian Standard Time' }) }
    @{ Names = @('亚美尼亚', 'armenia', '埃里温'); ZoneList = @(@{ City = '埃里温'; Id = 'Caucasus Standard Time' }) }

    # ---------- 其余欧洲 ----------
    @{ Names = @('立陶宛', 'lithuania'); ZoneList = @(@{ City = '维尔纽斯'; Id = 'FLE Standard Time' }) }
    @{ Names = @('拉脱维亚', 'latvia'); ZoneList = @(@{ City = '里加'; Id = 'FLE Standard Time' }) }
    @{ Names = @('爱沙尼亚', 'estonia'); ZoneList = @(@{ City = '塔林'; Id = 'FLE Standard Time' }) }
    @{ Names = @('摩尔多瓦', 'moldova'); ZoneList = @(@{ City = '基希讷乌'; Id = 'FLE Standard Time' }) }
    @{ Names = @('斯洛文尼亚', 'slovenia'); ZoneList = @(@{ City = '卢布尔雅那'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('波黑', '波斯尼亚', 'bosnia'); ZoneList = @(@{ City = '萨拉热窝'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('黑山', 'montenegro'); ZoneList = @(@{ City = '波德戈里察'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('北马其顿', '马其顿', 'macedonia'); ZoneList = @(@{ City = '斯科普里'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('阿尔巴尼亚', 'albania'); ZoneList = @(@{ City = '地拉那'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('马耳他', 'malta'); ZoneList = @(@{ City = '瓦莱塔'; Id = 'Central European Standard Time' }) }
    @{ Names = @('卢森堡', 'luxembourg'); ZoneList = @(@{ City = '卢森堡'; Id = 'Romance Standard Time' }) }
    @{ Names = @('塞浦路斯', 'cyprus'); ZoneList = @(@{ City = '尼科西亚'; Id = 'E. Europe Standard Time' }) }

    # ---------- 欧洲补充 / 小国与属地 ----------
    @{ Names = @('科索沃', 'kosovo', '普里什蒂纳', 'pristina'); ZoneList = @(@{ City = '普里什蒂纳'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('摩纳哥', 'monaco'); ZoneList = @(@{ City = '摩纳哥'; Id = 'Romance Standard Time' }) }
    @{ Names = @('安道尔', 'andorra'); ZoneList = @(@{ City = '安道尔城'; Id = 'Romance Standard Time' }) }
    @{ Names = @('列支敦士登', 'liechtenstein', '瓦杜兹'); ZoneList = @(@{ City = '瓦杜兹'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('圣马力诺', 'san marino', 'sanmarino'); ZoneList = @(@{ City = '圣马力诺'; Id = 'Central Europe Standard Time' }) }
    @{ Names = @('梵蒂冈', 'vatican'); ZoneList = @(@{ City = '梵蒂冈城'; Id = 'W. Europe Standard Time' }) }
    @{ Names = @('格陵兰', 'greenland', '努克'); ZoneList = @(@{ City = '努克'; Id = 'Greenland Standard Time' }) }
    @{ Names = @('塞舌尔', 'seychelles', '维多利亚'); ZoneList = @(@{ City = '维多利亚'; Id = 'Mauritius Standard Time' }) }
    @{ Names = @('百慕大', 'bermuda', '汉密尔顿'); ZoneList = @(@{ City = '汉密尔顿'; Id = 'Atlantic Standard Time' }) }
    @{ Names = @('关岛', 'guam', '阿加尼亚'); ZoneList = @(@{ City = '阿加尼亚'; Id = 'West Pacific Standard Time' }) }
    @{ Names = @('夏威夷', 'hawaii', '火奴鲁鲁'); ZoneList = @(@{ City = '檀香山'; Id = 'Hawaiian Standard Time' }) }

    # ---------- 其余美洲 ----------
    @{ Names = @('萨尔瓦多', 'el salvador'); ZoneList = @(@{ City = '圣萨尔瓦多'; Id = 'Central America Standard Time' }) }
    @{ Names = @('洪都拉斯', 'honduras'); ZoneList = @(@{ City = '特古西加尔巴'; Id = 'Central America Standard Time' }) }
    @{ Names = @('尼加拉瓜', 'nicaragua'); ZoneList = @(@{ City = '马那瓜'; Id = 'Central America Standard Time' }) }
    @{ Names = @('伯利兹', 'belize'); ZoneList = @(@{ City = '贝尔莫潘'; Id = 'Central America Standard Time' }) }
    @{ Names = @('多米尼加', 'dominican'); ZoneList = @(@{ City = '圣多明各'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('海地', 'haiti'); ZoneList = @(@{ City = '太子港'; Id = 'Eastern Standard Time' }) }
    @{ Names = @('波多黎各', 'puerto rico'); ZoneList = @(@{ City = '圣胡安'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('巴哈马', 'bahamas'); ZoneList = @(@{ City = '拿骚'; Id = 'Eastern Standard Time' }) }
    @{ Names = @('特立尼达', 'trinidad'); ZoneList = @(@{ City = '西班牙港'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('巴巴多斯', 'barbados'); ZoneList = @(@{ City = '布里奇敦'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('圭亚那', 'guyana'); ZoneList = @(@{ City = '乔治敦'; Id = 'SA Western Standard Time' }) }
    @{ Names = @('苏里南', 'suriname'); ZoneList = @(@{ City = '帕拉马里博'; Id = 'SA Eastern Standard Time' }) }

    # ---------- 其余亚洲 / 大洋洲 ----------
    @{ Names = @('马尔代夫', 'maldives', '马累'); ZoneList = @(@{ City = '马累'; Id = 'West Asia Standard Time' }) }
    @{ Names = @('不丹', 'bhutan'); ZoneList = @(@{ City = '廷布'; Id = 'Central Asia Standard Time' }) }
    @{ Names = @('东帝汶', 'timor', '帝力'); ZoneList = @(@{ City = '帝力'; Id = 'Tokyo Standard Time' }) }
    @{ Names = @('巴布亚新几内亚', 'papua new guinea', 'png'); ZoneList = @(@{ City = '莫尔兹比港'; Id = 'West Pacific Standard Time' }) }
)

# ============================================================
#  3. 核心函数
# ============================================================
function Format-Offset {
    param([TimeSpan]$Offset)
    $sign = '+'
    if ($Offset.TotalMinutes -lt 0) { $sign = '-' }
    $h = [Math]::Abs($Offset.Hours)
    $m = [Math]::Abs($Offset.Minutes)
    if ($m -eq 0) { return "UTC$sign$h" }
    return ('UTC{0}{1}:{2:00}' -f $sign, $h, $m)
}

function Get-ZoneInfo {
    param([string]$ZoneId, [string]$Label)
    $tz = $null
    $candidates = @($ZoneId)
    if ($script:ZoneFallback.ContainsKey($ZoneId)) { $candidates += $script:ZoneFallback[$ZoneId] }
    foreach ($cand in $candidates) {
        if ([string]::IsNullOrWhiteSpace($cand)) { continue }
        try { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById($cand); break } catch { }
    }
    if ($null -eq $tz) { return $null }

    $utc = [DateTime]::UtcNow
    $local = [System.TimeZoneInfo]::ConvertTimeFromUtc($utc, $tz)
    $off = $tz.GetUtcOffset($utc)
    return [pscustomobject]@{
        ZoneId     = $ZoneId
        Label      = $Label
        Local      = $local
        OffsetText = (Format-Offset $off)
        IsDst      = $tz.IsDaylightSavingTime($local)
    }
}

function Resolve-Query {
    param([string]$Query)
    $n = ($Query -replace '\s', '').ToLower()
    if ([string]::IsNullOrEmpty($n)) { return $null }

    # ---- 第一轮：按城市名 / 城市别名匹配（输入"纽约"直接定位纽约时间）----
    $cityExact = @(); $cityPrefix = @()
    foreach ($row in $script:CountryTable) {
        foreach ($z in $row['ZoneList']) {
            $names = @($z.City) + @($z['Alias'])
            $hit = $null
            foreach ($c in $names) {
                if ([string]::IsNullOrEmpty($c)) { continue }
                $cc = $c.Replace(' ', '').ToLower()
                if ($cc -eq $n) { $hit = 'exact'; break }
                elseif ($cc.StartsWith($n)) { $hit = 'prefix' }
            }
            if ($hit -eq 'exact') { $cityExact += , @($row, $z) }
            elseif ($hit -eq 'prefix') { $cityPrefix += , @($row, $z) }
        }
    }
    if ($cityExact.Count -gt 0) {
        return [pscustomobject]@{ Row = $cityExact[0][0]; Zone = $cityExact[0][1] }
    }
    if ($cityPrefix.Count -gt 0) {
        return [pscustomobject]@{ Row = $cityPrefix[0][0]; Zone = $cityPrefix[0][1] }
    }

    # ---- 第二轮：按国家 / 地区名匹配 ----
    $exact = @(); $prefix = @(); $contains = @()
    foreach ($row in $script:CountryTable) {
        $hit = $null
        foreach ($k in $row['Names']) {
            $kk = $k.Replace(' ', '').ToLower()
            if ($kk -eq $n) { $hit = 'exact'; break }
            elseif ($kk.StartsWith($n)) { if (-not $hit) { $hit = 'prefix' } }
            elseif ($kk.Contains($n)) { if (-not $hit) { $hit = 'contains' } }
        }
        if ($hit -eq 'exact') { $exact += $row }
        elseif ($hit -eq 'prefix') { $prefix += $row }
        elseif ($hit -eq 'contains') { $contains += $row }
    }
    if ($exact.Count -gt 0) { return [pscustomobject]@{ Row = $exact[0]; Zone = $null } }
    if ($prefix.Count -gt 0) { return [pscustomobject]@{ Row = $prefix[0]; Zone = $null } }
    if ($contains.Count -gt 0) { return [pscustomobject]@{ Row = $contains[0]; Zone = $null } }
    return $null
}

# ============================================================
#  4. 自检模式（不出界面，只验证时区表）
# ============================================================
if ($SelfTest) {
    $bad = @()
    $total = 0
    foreach ($row in $script:CountryTable) {
        foreach ($z in $row['ZoneList']) {
            $total++
            $info = Get-ZoneInfo -ZoneId $z.Id -Label $z.City
            if ($null -eq $info) {
                $bad += ("{0} -> {1}" -f $row['Names'][0], $z.Id)
                continue
            }
            $dst = ''
            if ($info.IsDst) { $dst = '[DST]' }
            Write-Host ('{0,-14}{1,-12}{2,-34}{3}  {4}{5}' -f $row['Names'][0], $z.City, $z.Id, $info.Local.ToString('MM-dd HH:mm'), $info.OffsetText, $dst)
        }
    }
    Write-Host ''
    Write-Host ('时区总数: {0}' -f $total)
    Write-Host '--- 查询测试 ---'
    foreach ($q in @('日本', '美国', '德国', 'germany', '迪拜', '英国', 'UK', '澳大利亚', '尼泊尔', '越南',
            '马里', '马来西亚', '刚果金', '格鲁吉亚', '马尔代夫', '巴勒斯坦', '江苏', '火星',
            '纽约', '洛杉矶', '旧金山', '华盛顿', '西雅图', '伦敦', '巴黎', '上海', '悉尼', '多伦多', '东京', '新德里')) {
        $r = Resolve-Query -Query $q
        if ($null -eq $r) { Write-Host ("'{0}' -> 无匹配" -f $q) }
        elseif ($null -ne $r.Zone) { Write-Host ("'{0}' -> 城市 {1}，属于{2}" -f $q, $r.Zone.City, $r.Row['Names'][0]) }
        else { Write-Host ("'{0}' -> {1}（{2} 个时区）" -f $q, $r.Row['Names'][0], $r.Row['ZoneList'].Count) }
    }
    Write-Host ''
    if ($bad.Count -gt 0) {
        Write-Host '缺失时区:'
        $bad | ForEach-Object { Write-Host "  $_" }
        exit 1
    }
    Write-Host 'ALL OK'
    exit 0
}

# ============================================================
#  5. 单实例 + 配置
# ============================================================
$mutex = New-Object System.Threading.Mutex($false, 'Local\DeskClockWidget_SingleInstance')
if ([string]::IsNullOrEmpty($Preview)) {
    if (-not $mutex.WaitOne(0)) {
        Write-Host '世界时钟已在运行。'
        exit 0
    }
}

$script:ConfigDir = Join-Path $env:APPDATA 'DeskClockWidget'
$script:ConfigPath = Join-Path $script:ConfigDir 'config.json'
if (-not (Test-Path -LiteralPath $script:ConfigDir)) {
    New-Item -ItemType Directory -Path $script:ConfigDir -Force | Out-Null
}

$script:State = @{
    ZoneId = $null
    City   = ''
    Query  = ''
}

# ---------- 毛玻璃开关 ----------
$script:Acrylic = $true
$script:UseRounded = $false

function Set-RoundClip {
    if (-not $script:UseRounded) { return }
    if (-not $script:AcrylicReady) { return }
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($script:Window)).Handle
    if ($hwnd -eq [IntPtr]::Zero) { return }
    $px = [AcrylicHelper]::WindowWidthPx($hwnd)
    if ($px -le 0) { return }
    $scale = 1.0
    if ($script:Window.ActualWidth -gt 0) { $scale = $px / $script:Window.ActualWidth }
    [void][AcrylicHelper]::RoundCorners($hwnd, [int][math]::Round(17 * $scale))
}

function Set-Backdrop {
    param([bool]$On)
    if (-not $script:AcrylicReady) { $script:Acrylic = $false; return }
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($script:Window)).Handle
    if ($hwnd -eq [IntPtr]::Zero) { return }
    if ($On) {
        # Win10 实测：模糊铺满整个窗口矩形，且和圆角裁剪互斥 —— 开模糊就只能是方角
        [void][AcrylicHelper]::ClearClip($hwnd)
        $script:UseRounded = $false
        # 参数：透明度 a、R、G、B —— 模糊只做质感，暗度靠卡片自身背景
        [void][AcrylicHelper]::EnableAcrylic($hwnd, 0x48, 0x10, 0x14, 0x1C)
    } else {
        [void][AcrylicHelper]::Disable($hwnd)
        $script:UseRounded = $true
        Set-RoundClip
    }
    # 卡片外形跟着变：毛玻璃用方角 + 半透明，纯色卡片用圆角 + 不透明
    if ($On) {
        $script:Ui.Card.CornerRadius = New-Object System.Windows.CornerRadius 0
        $script:Ui.Card.Background = $script:BrushGlass
    } else {
        $script:Ui.Card.CornerRadius = New-Object System.Windows.CornerRadius 16
        $script:Ui.Card.Background = $script:BrushSolid
    }
    $script:Acrylic = $On
}

function Save-Config {
    if (-not [string]::IsNullOrEmpty($Preview)) { return }   # 预览模式窗口在屏幕外，不能把坐标写进配置
    try {
        $cfg = [ordered]@{
            ZoneId  = $script:State.ZoneId
            City    = $script:State.City
            Query   = $script:State.Query
            Left    = [math]::Round($script:Window.Left, 1)
            Top     = [math]::Round($script:Window.Top, 1)
            Topmost = $script:Window.Topmost
            Acrylic = $script:Acrylic
            AutoHide = $script:AutoHide
        }
        $json = $cfg | ConvertTo-Json
        [System.IO.File]::WriteAllText($script:ConfigPath, $json, [System.Text.UTF8Encoding]::new($true))
    } catch { }
}

# ============================================================
#  6. 界面
# ============================================================
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="世界时钟" Width="300" Height="148"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize"
        WindowStartupLocation="Manual" UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#1FFFFFFF"/>
      <Setter Property="Foreground" Value="#FFE8EFFF"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="FontFamily" Value="Microsoft YaHei UI"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#3D7CC4FF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="FontFamily" Value="Microsoft YaHei UI"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>
  </Window.Resources>

  <Border x:Name="Card" CornerRadius="0" BorderThickness="1" BorderBrush="#2EFFFFFF">
    <Border.Background>
      <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
        <GradientStop Color="#9614181F" Offset="0"/>
        <GradientStop Color="#A606080C" Offset="1"/>
      </LinearGradientBrush>
    </Border.Background>
    <Grid Margin="15,11,15,13">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <Border Grid.Row="0" CornerRadius="8" Background="#18FFFFFF" Height="27">
        <Grid>
          <TextBlock x:Name="Watermark" Text="输入国家名，回车" Foreground="#59FFFFFF" FontSize="11.5"
                     VerticalAlignment="Center" Margin="10,0,26,0" IsHitTestVisible="False"/>
          <TextBox x:Name="InputBox" Background="Transparent" BorderThickness="0" Foreground="White"
                   FontSize="12.5" FontFamily="Microsoft YaHei UI" VerticalAlignment="Center"
                   Margin="7,0,26,0" CaretBrush="#FF7CC4FF"/>
          <TextBlock x:Name="CloseBtn" Text="✕" Foreground="#7AFFFFFF" FontSize="10.5"
                     HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0" Cursor="Hand"/>
        </Grid>
      </Border>

      <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="3,7,0,0">
        <TextBlock x:Name="TimeText" Text="--:--" Margin="0,0,0,0"
                   FontFamily="Consolas, Microsoft YaHei UI" FontSize="40" FontWeight="SemiBold"
                   Foreground="#FFF3F7FF"/>
        <TextBlock x:Name="SecText" Text="--" Margin="6,0,0,4"
                   FontFamily="Consolas, Microsoft YaHei UI" FontSize="19" FontWeight="Normal"
                   Foreground="#80D8E4F5" VerticalAlignment="Bottom"/>
      </StackPanel>

      <StackPanel Grid.Row="2" Margin="4,0,0,0">
        <TextBlock x:Name="PlaceText" Text="中国 · 北京" FontSize="12" FontFamily="Microsoft YaHei UI"
                   Foreground="#B8DCE7FF"/>
        <TextBlock x:Name="MetaText" Text="" FontSize="10" FontFamily="Microsoft YaHei UI"
                   Foreground="#7AFFFFFF" Margin="0,3,0,0"/>
      </StackPanel>
    </Grid>
  </Border>
</Window>
'@

$script:Window = [Windows.Markup.XamlReader]::Parse($xaml)

$script:Ui = @{
    Input     = $script:Window.FindName('InputBox')
    Watermark = $script:Window.FindName('Watermark')
    Time      = $script:Window.FindName('TimeText')
    Sec       = $script:Window.FindName('SecText')
    Place     = $script:Window.FindName('PlaceText')
    Meta      = $script:Window.FindName('MetaText')
    CloseBtn  = $script:Window.FindName('CloseBtn')
    Card      = $script:Window.FindName('Card')
}

foreach ($k in @($script:Ui.Keys)) {
    if ($null -eq $script:Ui[$k]) { throw "界面元素缺失: $k" }
}

# 卡片底色：毛玻璃模式（半透明，让模糊透出来）/ 纯色模式（不透明，保证对比度）
function New-CardBrush([string]$c1, [string]$c2) {
    $b = New-Object System.Windows.Media.LinearGradientBrush
    $b.StartPoint = New-Object System.Windows.Point 0, 0
    $b.EndPoint = New-Object System.Windows.Point 1, 1
    $b.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString($c1)), 0.0))
    $b.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.ColorConverter]::ConvertFromString($c2)), 1.0))
    $b.Freeze()
    return $b
}
$script:BrushGlass = New-CardBrush '#9614181F' '#A606080C'
$script:BrushSolid = New-CardBrush '#F2161B24' '#F80C0F14'

# ---------- 多时区国家的城市浮层 ----------
$popXaml = @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        CornerRadius="12" Background="#FC0B0E13" BorderThickness="1" BorderBrush="#26FFFFFF" Padding="9,8,9,8">
  <Border.Resources>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#1FFFFFFF"/>
      <Setter Property="Foreground" Value="#FFE8EFFF"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="FontFamily" Value="Microsoft YaHei UI"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#3D7CC4FF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Border.Resources>
  <StackPanel>
    <TextBlock x:Name="PickerTitle" Text="选择城市" FontSize="10.5" FontFamily="Microsoft YaHei UI"
               Foreground="#8FFFFFFF" Margin="3,0,0,6"/>
    <WrapPanel x:Name="PickerList" Orientation="Horizontal"/>
  </StackPanel>
</Border>
'@

$popContent = [Windows.Markup.XamlReader]::Parse($popXaml)
$popContent.Width = 300
$script:PickerList = $popContent.FindName('PickerList')
$script:PickerTitle = $popContent.FindName('PickerTitle')
if ($null -eq $script:PickerList) { throw '浮层列表未创建' }

$script:Pop = New-Object System.Windows.Controls.Primitives.Popup
$script:Pop.AllowsTransparency = $true
$script:Pop.StaysOpen = $false
$script:Pop.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Bottom
$script:Pop.PlacementTarget = $script:Window
$script:Pop.HorizontalOffset = 0
$script:Pop.VerticalOffset = 6
$script:Pop.Child = $popContent

# ---------- 显示刷新 ----------
function Update-Display {
    if ([string]::IsNullOrEmpty($script:State.ZoneId)) { return }
    $z = Get-ZoneInfo -ZoneId $script:State.ZoneId -Label $script:State.City
    if ($null -eq $z) {
        $script:Ui.Place.Text = '时区不可用'
        $script:Ui.Meta.Text = $script:State.ZoneId
        return
    }
    $script:Ui.Time.Text = $z.Local.ToString('HH:mm')
    $script:Ui.Sec.Text = $z.Local.ToString('ss')
    if ([string]::IsNullOrEmpty($script:State.City)) {
        $script:Ui.Place.Text = $script:State.Query
    } else {
        $script:Ui.Place.Text = ('{0} · {1}' -f $script:State.City, $script:State.Query)
    }
    $weekCn = '日一二三四五六'
    $w = $weekCn[[int]$z.Local.DayOfWeek]
    $dstTag = ''
    if ($z.IsDst) { $dstTag = ' · 夏令时' }
    $script:Ui.Meta.Text = ('{0}月{1}日 周{2}   {3}{4}' -f $z.Local.Month, $z.Local.Day, $w, $z.OffsetText, $dstTag)
}

function Set-Zone {
    param([string]$CountryName, [string]$City, [string]$ZoneId)
    $script:State.Query = $CountryName
    $script:State.City = $City
    $script:State.ZoneId = $ZoneId
    Update-Display
    Save-Config
}

function Hide-Picker {
    $script:Pop.IsOpen = $false
    $script:PickerList.Children.Clear()
    $script:PendingRow = $null
}

function Show-Picker {
    param($Row)
    $script:PendingRow = $Row
    $list = $script:PickerList
    $list.Children.Clear()
    $script:PickerTitle.Text = ('{0} · 选时区（Esc 取消）' -f $Row['Names'][0])
    $seen = @{}
    foreach ($zone in $Row['ZoneList']) {
        if ($seen.ContainsKey($zone.Id)) { continue }
        $seen[$zone.Id] = $true
        $z = Get-ZoneInfo -ZoneId $zone.Id -Label $zone.City
        $timeText = '--:--'
        if ($null -ne $z) { $timeText = $z.Local.ToString('HH:mm') }
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = ('{0} {1}' -f $zone.City, $timeText)
        $btn.Width = 136
        $btn.Height = 26
        $btn.Margin = '1,1,1,2'
        $btn.Padding = '8,0,0,0'
        $btn.Tag = @{ Country = $Row['Names'][0]; City = $zone.City; Id = $zone.Id }
        $btn.Add_Click({
                param($s, $e)
                $t = $s.Tag
                Set-Zone -CountryName $t.Country -City $t.City -ZoneId $t.Id
                Hide-Picker
                $script:Ui.Input.Text = ''
            })
        $list.Children.Add($btn) | Out-Null
    }

    # 卡片在屏幕底部时，浮层往上弹，别顶出屏幕
    $popContent.Measure([System.Windows.Size]::new(300, [double]::PositiveInfinity))
    $popH = $popContent.DesiredSize.Height
    $waBottom = [System.Windows.SystemParameters]::WorkArea.Bottom
    if (($script:Window.Top + $script:Window.Height + $popH + 14) -gt $waBottom) {
        $script:Pop.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Top
        $script:Pop.VerticalOffset = -6
    } else {
        $script:Pop.Placement = [System.Windows.Controls.Primitives.PlacementMode]::Bottom
        $script:Pop.VerticalOffset = 6
    }
    $script:Pop.IsOpen = $true
}

function Submit-Query {
    $q = $script:Ui.Input.Text
    if ([string]::IsNullOrWhiteSpace($q)) { return }
    $q = $q.Trim()
    $hit = Resolve-Query -Query $q
    if ($null -eq $hit) {
        $script:Ui.Place.Text = ('没有找到「{0}」' -f $q)
        $script:Ui.Meta.Text = '国家名或城市名都行，如 日本 / 纽约 / Germany'
        return
    }
    if ($null -ne $hit.Zone) {
        # 直接命中城市
        Hide-Picker
        Set-Zone -CountryName $hit.Row['Names'][0] -City $hit.Zone.City -ZoneId $hit.Zone.Id
        $script:Ui.Input.Text = ''
        return
    }
    $row = $hit.Row
    # 多个城市但同属一个时区（中国、日本、印度这类），直接取第一个，不必弹选择框
    $ids = @($row['ZoneList'] | ForEach-Object { $_.Id } | Sort-Object -Unique)
    if ($ids.Count -eq 1) {
        Hide-Picker
        $z = $row['ZoneList'][0]
        Set-Zone -CountryName $row['Names'][0] -City $z.City -ZoneId $z.Id
        $script:Ui.Input.Text = ''
    } else {
        Show-Picker -Row $row
        $script:Ui.Input.Text = ''
    }
}

# ---------- 事件 ----------
$script:Ui.CloseBtn.Add_MouseLeftButtonUp({ $script:Window.Close() })

$script:Ui.Input.Add_TextChanged({
        param($s, $e)
        if ([string]::IsNullOrEmpty($s.Text)) { $script:Ui.Watermark.Visibility = 'Visible' }
        else { $script:Ui.Watermark.Visibility = 'Collapsed' }
    })

$script:Ui.Input.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) { Submit-Query; $e.Handled = $true }
        elseif ($e.Key -eq [System.Windows.Input.Key]::Escape) { Hide-Picker; $s.Text = ''; $e.Handled = $true }
    })

# ============================================================
#  边缘吸附 + 自动隐藏
# ============================================================
$script:DockEdge     = 'none'   # left / right / top / bottom / none
$script:AutoHide     = $true
$script:Hidden       = $false
$script:Sliding      = $false
$script:OutsideTicks = 0
$script:Sliver       = 5        # 收起后露在屏幕上的宽度
$script:EdgeMargin   = 8        # 贴边时留的空隙
$script:SnapDist     = 26       # 距离边缘多近算吸附
$script:HideTicks    = 3        # 鼠标离开几拍后收起（一拍 250ms）
$script:WarmTicks    = 10       # 启动后缓几拍再允许收起

function Get-DipScale {
    try {
        $src = [System.Windows.PresentationSource]::FromVisual($script:Window)
        if ($null -ne $src) {
            $m = $src.CompositionTarget.TransformToDevice
            if ($m.M11 -gt 0) { return [double]$m.M11 }
        }
    } catch { }
    return 1.0
}

# 算出吸附目标位置 + 贴的是哪条边
function Get-SnapTarget {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $w = $script:Window.Width
    $h = $script:Window.Height
    $l = $script:Window.Left
    $t = $script:Window.Top
    $m = $script:EdgeMargin
    $d = $script:SnapDist

    $targetL = $l
    $targetT = $t
    $edge = 'none'

    if ([math]::Abs($l - ($wa.Left + $m)) -le $d) { $targetL = $wa.Left + $m; $edge = 'left' }
    elseif ([math]::Abs(($l + $w) - ($wa.Right - $m)) -le $d) { $targetL = $wa.Right - $m - $w; $edge = 'right' }

    if ($edge -eq 'none') {
        if ([math]::Abs($t - ($wa.Top + $m)) -le $d) { $targetT = $wa.Top + $m; $edge = 'top' }
        elseif ([math]::Abs(($t + $h) - ($wa.Bottom - $m)) -le $d) { $targetT = $wa.Bottom - $m - $h; $edge = 'bottom' }
    }

    return [pscustomobject]@{ Left = $targetL; Top = $targetT; Edge = $edge }
}

# 逐帧滑动窗口
function Slide-To {
    param([double]$L, [double]$T)
    $script:SlideTo = @($L, $T)
    if ($null -eq $script:SlideTimer) {
        $script:SlideTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:SlideTimer.Interval = [TimeSpan]::FromMilliseconds(15)
        $script:SlideTimer.Add_Tick({
                $tx = $script:SlideTo[0]
                $ty = $script:SlideTo[1]
                $dx = $tx - $script:Window.Left
                $dy = $ty - $script:Window.Top
                $step = 26.0
                if ([math]::Abs($dx) -le $step -and [math]::Abs($dy) -le $step) {
                    $script:Window.Left = $tx
                    $script:Window.Top = $ty
                    $script:SlideTimer.Stop()
                    $script:Sliding = $false
                    if ($script:Acrylic) { Set-Backdrop -On $true }
                } else {
                    if ($dx -ne 0) { $script:Window.Left = $script:Window.Left + [math]::Sign($dx) * [math]::Min($step, [math]::Abs($dx)) }
                    if ($dy -ne 0) { $script:Window.Top = $script:Window.Top + [math]::Sign($dy) * [math]::Min($step, [math]::Abs($dy)) }
                }
            })
    }
    $script:Sliding = $true
    $script:SlideTimer.Start()
}

function Get-HiddenPoint {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $w = $script:Window.Width
    $h = $script:Window.Height
    $s = $script:Sliver
    if ($script:DockEdge -eq 'right') { return @(($wa.Right - $s), $script:Window.Top) }
    if ($script:DockEdge -eq 'left') { return @((($wa.Left + $s) - $w), $script:Window.Top) }
    if ($script:DockEdge -eq 'top') { return @($script:Window.Left, (($wa.Top + $s) - $h)) }
    if ($script:DockEdge -eq 'bottom') { return @($script:Window.Left, ($wa.Bottom - $s)) }
    return $null
}

function Get-ShownPoint {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $w = $script:Window.Width
    $h = $script:Window.Height
    $m = $script:EdgeMargin
    if ($script:DockEdge -eq 'right') { return @(($wa.Right - $m - $w), $script:Window.Top) }
    if ($script:DockEdge -eq 'left') { return @(($wa.Left + $m), $script:Window.Top) }
    if ($script:DockEdge -eq 'top') { return @($script:Window.Left, ($wa.Top + $m)) }
    if ($script:DockEdge -eq 'bottom') { return @($script:Window.Left, ($wa.Bottom - $m - $h)) }
    return $null
}

function Hide-ToEdge {
    if ($script:Hidden -or $script:DockEdge -eq 'none' -or $script:Sliding) { return }
    $p = Get-HiddenPoint
    if ($null -eq $p) { return }
    $script:Hidden = $true
    $script:OutsideTicks = 0
    Slide-To $p[0] $p[1]
}

function Show-FromEdge {
    if (-not $script:Hidden) { return }
    $script:Hidden = $false
    $script:OutsideTicks = 0
    $p = Get-ShownPoint
    if ($null -eq $p) { return }
    Slide-To $p[0] $p[1]
}

# 拖拽结束时：吸附 + 重新判定贴边
function Complete-Drag {
    $script:Hidden = $false
    $script:OutsideTicks = 0
    $snap = Get-SnapTarget
    $script:DockEdge = $snap.Edge
    if ($snap.Edge -ne 'none') {
        Slide-To $snap.Left $snap.Top
    } elseif ($script:Acrylic) {
        Set-Backdrop -On $true
    }
    Save-Config
}

# 每 250ms 看一眼鼠标在不在卡片上
function Update-Watch {
    if (-not $script:AutoHide) {
        if ($script:Hidden) { Show-FromEdge }
        return
    }
    if ($script:DockEdge -eq 'none') { return }
    # 刚启动的 2 秒内先别急着收，让人看见它出来了
    if ($script:WarmTicks -gt 0) { $script:WarmTicks--; return }
    try { if ($script:Pop.IsOpen) { $script:OutsideTicks = 0; return } } catch { }
    if ($script:Sliding) { return }

    $scale = Get-DipScale
    $c = [AcrylicHelper]::Cursor()
    $cx = ([int]($c -shr 32)) / $scale
    $cy = ([int]($c -band 0xFFFF)) / $scale

    $w = $script:Window.Width
    $h = $script:Window.Height
    $l = $script:Window.Left
    $t = $script:Window.Top

    if ($script:Hidden) {
        $pad = 14
        if ($cx -ge ($l - $pad) -and $cx -le ($l + $w + $pad) -and $cy -ge ($t - $pad) -and $cy -le ($t + $h + $pad)) {
            Show-FromEdge
        }
        return
    }

    # 显示状态：鼠标是否算"还在卡片上"。贴着边时，卡片到屏幕边缘那一条也算
    $inY = ($cy -ge ($t - 2) -and $cy -le ($t + $h + 2))
    $inX = ($cx -ge ($l - 2) -and $cx -le ($l + $w + 2))
    $over = ($inY -and $inX)
    if (-not $over) {
        $wa = [System.Windows.SystemParameters]::WorkArea
        if ($script:DockEdge -eq 'right') { $over = ($inY -and $cx -gt $l) }
        elseif ($script:DockEdge -eq 'left') { $over = ($inY -and $cx -lt ($l + $w)) }
        elseif ($script:DockEdge -eq 'top') { $over = ($inX -and $cy -lt ($t + $h)) }
        elseif ($script:DockEdge -eq 'bottom') { $over = ($inX -and $cy -gt $t) }
    }
    # 正在输入查询词的时候别收走
    $busy = $false
    try { $busy = ($script:Ui.Input.Text -ne '') } catch { }
    if ($over -or $busy) { $script:OutsideTicks = 0; return }

    $script:OutsideTicks++
    if ($script:OutsideTicks -ge $script:HideTicks) { Hide-ToEdge }
}

$script:Window.Add_MouseLeftButtonDown({
        param($s, $e)
        $src = $e.OriginalSource
        if ($src -is [System.Windows.Controls.TextBox]) { return }
        if ($src -is [System.Windows.Controls.Button]) { return }
        if ($script:Hidden) { Show-FromEdge; return }
        try { $script:Window.DragMove() } catch { }
        Complete-Drag
    })

# 拖动过程中模糊层可能停在旧画面上，停下来后重新下发一次让它刷新
$script:MoveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:MoveTimer.Interval = [TimeSpan]::FromMilliseconds(120)
$script:MoveTimer.Add_Tick({
        $script:MoveTimer.Stop()
        if ($script:Acrylic) { Set-Backdrop -On $true }
    })
$script:Window.Add_LocationChanged({
        param($s, $e)
        if ($script:Acrylic) { $script:MoveTimer.Stop(); $script:MoveTimer.Start() }
    })

# 自动隐藏的监听：每 250ms 看一次鼠标位置
$script:WatchTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:WatchTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:WatchTimer.Add_Tick({ Update-Watch })
$script:WatchTimer.Start()

$script:Window.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Escape) { Hide-Picker; $script:Ui.Input.Text = '' }
    })

$script:Window.Add_Closing({
        try { $script:Pop.IsOpen = $false } catch { }
        Save-Config
    })

# ---------- 右键菜单 ----------
$menu = New-Object System.Windows.Controls.ContextMenu
$miTop = New-Object System.Windows.Controls.MenuItem
$miTop.Header = '取消置顶'
$miTop.Add_Click({
        $script:Window.Topmost = -not $script:Window.Topmost
        $miTop.Header = '置顶窗口'
        if ($script:Window.Topmost) { $miTop.Header = '取消置顶' }
        Save-Config
    })
$miReset = New-Object System.Windows.Controls.MenuItem
$miReset.Header = '重置位置到右下角'
$miReset.Add_Click({
        $wa = [System.Windows.SystemParameters]::WorkArea
        $script:Hidden = $false
        $script:Window.Left = $wa.Right - $script:Window.Width - $script:EdgeMargin
        $script:Window.Top = $wa.Bottom - $script:Window.Height - $script:EdgeMargin
        $script:DockEdge = (Get-SnapTarget).Edge
        Save-Config
    })
$miAcrylic = New-Object System.Windows.Controls.MenuItem
$miAcrylic.Header = '关闭毛玻璃'
$miAcrylic.Add_Click({
        Set-Backdrop -On (-not $script:Acrylic)
        $miAcrylic.Header = '关闭毛玻璃'
        if (-not $script:Acrylic) { $miAcrylic.Header = '开启毛玻璃' }
        Save-Config
    })
$miExit = New-Object System.Windows.Controls.MenuItem
$miExit.Header = '退出'
$miExit.Add_Click({ $script:Window.Close() })
$miAutoHide = New-Object System.Windows.Controls.MenuItem
$miAutoHide.Header = '关闭自动隐藏'
$miAutoHide.Add_Click({
        $script:AutoHide = -not $script:AutoHide
        $miAutoHide.Header = '关闭自动隐藏'
        if (-not $script:AutoHide) { $miAutoHide.Header = '开启自动隐藏'; Show-FromEdge }
        Save-Config
    })
$menu.Items.Add($miAcrylic) | Out-Null
$menu.Items.Add($miAutoHide) | Out-Null
$menu.Items.Add($miTop) | Out-Null
$menu.Items.Add($miReset) | Out-Null
$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
$menu.Items.Add($miExit) | Out-Null

$script:Window.Content.ContextMenu = $menu

$script:Window.Add_SourceInitialized({
        param($s, $e)
        Set-RoundClip
        Set-Backdrop -On $script:Acrylic
        if (-not $script:Acrylic) { $miAcrylic.Header = '开启毛玻璃' }
    })

$script:Window.Add_Loaded({
        param($s, $e)
        Set-RoundClip
    })

# ---------- 载入配置 / 初始位置 ----------
$wa = [System.Windows.SystemParameters]::WorkArea
$left = $wa.Right - $script:Window.Width - $script:EdgeMargin
$top = $wa.Bottom - $script:Window.Height - $script:EdgeMargin

if (Test-Path -LiteralPath $script:ConfigPath) {
    try {
        $raw = [System.IO.File]::ReadAllText($script:ConfigPath, [System.Text.Encoding]::UTF8)
        $cfg = $raw | ConvertFrom-Json
        if ($cfg.Left -and $cfg.Top) {
            $l = [double]$cfg.Left
            $t = [double]$cfg.Top
            if ($l -gt ($wa.Left - 40) -and $l -lt ($wa.Right - 60) -and $t -gt ($wa.Top - 40) -and $t -lt ($wa.Bottom - 60)) {
                $left = $l
                $top = $t
            }
        }
        if ($cfg.Topmost -eq $false) { $script:Window.Topmost = $false; $miTop.Header = '置顶窗口' }
        if ($cfg.Acrylic -eq $false) { $script:Acrylic = $false; $miAcrylic.Header = '开启毛玻璃' }
        if ($cfg.AutoHide -eq $false) { $script:AutoHide = $false; $miAutoHide.Header = '开启自动隐藏' }
        if ($cfg.ZoneId) {
            $script:State.ZoneId = $cfg.ZoneId
            $script:State.City = [string]$cfg.City
            $script:State.Query = [string]$cfg.Query
        }
    } catch { }
}

if ([string]::IsNullOrEmpty($script:State.ZoneId)) {
    $script:State.ZoneId = 'China Standard Time'
    $script:State.City = '北京'
    $script:State.Query = '中国'
}

$script:Window.Left = $left
$script:Window.Top = $top

# 上次就贴着边走的，继续认这条边，下次照样自动隐藏
$snapNow = Get-SnapTarget
if ($snapNow.Edge -ne 'none' -and ([math]::Abs($left - $snapNow.Left) -le 4 -or [math]::Abs($top - $snapNow.Top) -le 4)) {
    $script:DockEdge = $snapNow.Edge
}

Update-Display

# ---------- 秒表刷新 ----------
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromSeconds(1)
$script:Timer.Add_Tick({ Update-Display })
$script:Timer.Start()

$script:Window.Add_Loaded({
        param($s, $e)
        $script:Ui.Input.Focus() | Out-Null
    })

if (-not [string]::IsNullOrEmpty($Preview)) {
    $script:Window.Left = -3000
    $script:Window.Top = -3000
    $script:Window.Show()
    $script:Window.UpdateLayout()
    Start-Sleep -Milliseconds 500

    function Save-VisualPng {
        param($Visual, [double]$W, [double]$H, [string]$Path)
        if ($W -le 0) { $W = 300 }
        if ($H -le 0) { $H = 148 }
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]($W * 2), [int]($H * 2), 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($Visual)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [System.IO.File]::Create($Path)
        $enc.Save($fs)
        $fs.Close()
        Write-Host ('saved: {0} ({1}x{2})' -f $Path, [int]$W, [int]$H)
    }

    Save-VisualPng -Visual ([System.Windows.Media.Visual]$script:Window.Content) `
        -W $script:Window.Content.ActualWidth -H $script:Window.Content.ActualHeight -Path $Preview

    if (-not [string]::IsNullOrEmpty($PreviewZone)) {
        $hit = Resolve-Query -Query $PreviewZone
        $z = $null
        if ($null -ne $hit) {
            if ($null -ne $hit.Zone) { $z = $hit.Zone }
            elseif ($hit.Row['ZoneList'].Count -eq 1) { $z = $hit.Row['ZoneList'][0] }
        }
        if ($null -ne $z) {
            Set-Zone -CountryName $hit.Row['Names'][0] -City $z.City -ZoneId $z.Id
            $script:Window.UpdateLayout()
            Start-Sleep -Milliseconds 400
            Write-Host ('zone -> {0} {1}' -f $z.City, $script:State.ZoneId)
            $zPath = [System.IO.Path]::ChangeExtension($Preview, '.zone.png')
            Save-VisualPng -Visual ([System.Windows.Media.Visual]$script:Window.Content) `
                -W $script:Window.Content.ActualWidth -H $script:Window.Content.ActualHeight -Path $zPath
        } else {
            Write-Host ('zone: 未找到或多时区 {0}' -f $PreviewZone)
        }
    }

    if (-not [string]::IsNullOrEmpty($PreviewPicker)) {
        $hit = Resolve-Query -Query $PreviewPicker
        if ($null -ne $hit -and $null -eq $hit.Zone) {
            $row = $hit.Row
            Show-Picker -Row $row
            $script:Window.UpdateLayout()
            Start-Sleep -Milliseconds 600
            $pc = $script:Pop.Child
            Write-Host ('picker: zones={0} buttons={1} size={2}x{3} open={4} placement={5}' -f $row['ZoneList'].Count, $script:PickerList.Children.Count, [int]$pc.ActualWidth, [int]$pc.ActualHeight, $script:Pop.IsOpen, $script:Pop.Placement)
            $pickPath = [System.IO.Path]::ChangeExtension($Preview, '.picker.png')
            Save-VisualPng -Visual ([System.Windows.Media.Visual]$pc) -W $pc.ActualWidth -H $pc.ActualHeight -Path $pickPath
            $script:Pop.IsOpen = $false
        } else {
            Write-Host ('picker: 未找到 {0}' -f $PreviewPicker)
        }
    }

    $script:Timer.Stop()
    $script:Window.Close()
    exit 0
}

[void]$script:Window.ShowDialog()

$script:Timer.Stop()
try { $mutex.ReleaseMutex() } catch { }
