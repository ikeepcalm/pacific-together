// Pacific Together installer — ARDA / Olympic Exclusion Zone terminal UI.
// C# 5 (.NET Framework csc.exe built into Windows), WinForms + GDI+, zero external dependencies.
// Install logic stays in install.ps1; this app drives it, shows live component diagnostics, and manages language + hotkeys.
// No embedded payload (keeps AV clean). Test flags: --shot <png> [--tab 0|1|2] [--lang en|ru|zh].
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Pacific Together Installer")]
[assembly: System.Reflection.AssemblyProduct("Pacific Together")]
[assembly: System.Reflection.AssemblyDescription("ARDA Co-op Deployment Terminal for Pacific Drive")]
[assembly: System.Reflection.AssemblyVersion("0.9.8.5")]

static class Pal
{
    public static readonly Color
        Bg          = Color.FromArgb(0x11, 0x13, 0x10),
        Chassis     = Color.FromArgb(0x18, 0x1B, 0x16),
        Recess      = Color.FromArgb(0x0B, 0x0D, 0x0A),
        Rule        = Color.FromArgb(0x3D, 0x40, 0x35),
        RuleBright  = Color.FromArgb(0x7A, 0x7A, 0x68),
        Cream       = Color.FromArgb(0xEA, 0xE4, 0xD3),
        Muted       = Color.FromArgb(0x8D, 0x8F, 0x7E),
        Yellow      = Color.FromArgb(0xF2, 0xBE, 0x22),
        YellowHot   = Color.FromArgb(0xFF, 0xD4, 0x4D),
        YellowPress = Color.FromArgb(0xC4, 0x93, 0x14),
        InkDark     = Color.FromArgb(0x14, 0x13, 0x0D),
        Phosphor    = Color.FromArgb(0x63, 0xE6, 0xA8),
        ConsoleText = Color.FromArgb(0xC7, 0xD4, 0xBE),
        Rust        = Color.FromArgb(0xD9, 0x53, 0x38),
        RustFill    = Color.FromArgb(0x2C, 0x18, 0x14);
}

static class UI
{
    public static float Px = 1f;
    public static float Pt = 1f;
    public static int S(int v) { return (int)Math.Round(v * Px); }
    public static Font Head(float pt, bool bold)
    {
        if (Loc.Lang == "zh") return Make("Microsoft YaHei UI", "Segoe UI", pt, bold ? FontStyle.Bold : FontStyle.Regular);
        return Make("Bahnschrift SemiBold", "Segoe UI Semibold", pt, bold ? FontStyle.Bold : FontStyle.Regular);
    }
    public static Font Body(float pt)
    {
        if (Loc.Lang == "zh") return Make("Microsoft YaHei UI", "Segoe UI", pt, FontStyle.Regular);
        return Make("Segoe UI", "Arial", pt, FontStyle.Regular);
    }
    public static Font Mono(float pt, bool bold)
    {
        if (Loc.Lang == "zh") return Make("Microsoft YaHei UI", "Consolas", pt, bold ? FontStyle.Bold : FontStyle.Regular);
        return Make("Consolas", "Courier New", pt, bold ? FontStyle.Bold : FontStyle.Regular);
    }
    public static Font Code(float pt, bool bold)
    {
        return Make("Consolas", "Courier New", pt, bold ? FontStyle.Bold : FontStyle.Regular);
    }
    static Font Make(string a, string b, float pt, FontStyle st)
    {
        var f = new Font(a, pt * Pt, st);
        return f.Name.Equals(a, StringComparison.OrdinalIgnoreCase) ? f : new Font(b, pt * Pt, st);
    }

    public static void DrawCornerTicks(Graphics g, Rectangle r, Color color, int len)
    {
        using (var p = new Pen(color, Math.Max(1, S(1))))
        {
            g.DrawLine(p, r.Left, r.Top, r.Left + len, r.Top);
            g.DrawLine(p, r.Left, r.Top, r.Left, r.Top + len);
            g.DrawLine(p, r.Right - len, r.Top, r.Right, r.Top);
            g.DrawLine(p, r.Right, r.Top, r.Right, r.Top + len);
            g.DrawLine(p, r.Left, r.Bottom, r.Left + len, r.Bottom);
            g.DrawLine(p, r.Left, r.Bottom - len, r.Left, r.Bottom);
            g.DrawLine(p, r.Right - len, r.Bottom, r.Right, r.Bottom);
            g.DrawLine(p, r.Right, r.Bottom - len, r.Right, r.Bottom);
        }
    }
}

static class HotkeyCheck
{
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    const int Id = 0x7FFF;

    // 0 = free, 1 = conflict (ERROR_HOTKEY_ALREADY_REGISTERED = 1409), 2 = unavailable/error
    public static int Probe(IntPtr hwnd, int vk)
    {
        if (hwnd == IntPtr.Zero || vk <= 0) return 2;
        if (!RegisterHotKey(hwnd, Id, 0, (uint)vk))
            return Marshal.GetLastWin32Error() == 1409 ? 1 : 2;
        UnregisterHotKey(hwnd, Id);
        return 0;
    }
}

enum Kind { Normal, Primary, Danger, Tab }

class PtButton : Control, IButtonControl
{
    public Kind K = Kind.Normal;
    public bool Selected;
    bool hover, down;
    DialogResult dialogResult;

    public DialogResult DialogResult { get { return dialogResult; } set { dialogResult = value; } }
    public void NotifyDefault(bool value) { Invalidate(); }
    public void PerformClick() { if (Enabled) OnClick(EventArgs.Empty); }

    public PtButton(string text, Kind k)
    {
        K = k; Text = text;
        Font = k == Kind.Tab ? UI.Mono(9f, true) : UI.Mono(9.5f, true);
        SetStyle(ControlStyles.Selectable | ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        MouseEnter += delegate { hover = true; Invalidate(); };
        MouseLeave += delegate { hover = false; down = false; Invalidate(); };
        MouseDown += delegate (object s, MouseEventArgs me) { if (me.Button == MouseButtons.Left) { down = true; Focus(); Invalidate(); } };
        MouseUp += delegate { if (down) { down = false; Invalidate(); } };
        GotFocus += delegate { Invalidate(); };
        LostFocus += delegate { Invalidate(); };
        KeyDown += delegate (object s, KeyEventArgs ke)
        {
            if (ke.KeyCode == Keys.Space || ke.KeyCode == Keys.Enter) { PerformClick(); ke.Handled = true; }
        };
        Cursor = Cursors.Hand;
        AccessibleRole = AccessibleRole.PushButton;
    }

    protected override bool ProcessMnemonic(char charCode)
    {
        if (Enabled && Visible && IsMnemonic(charCode, Text))
        {
            Focus();
            PerformClick();
            return true;
        }
        return base.ProcessMnemonic(charCode);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.None;
        var r = new Rectangle(0, 0, Width - 1, Height - 1);
        Color fill = Pal.Chassis, fg = Pal.Cream, border = Pal.RuleBright;

        if (K == Kind.Tab)
        {
            fill = Selected ? Pal.Bg : (hover ? Color.FromArgb(0x20, 0x24, 0x1D) : Pal.Chassis);
            fg = Selected ? Pal.Yellow : (hover ? Pal.Cream : Pal.Muted);
            border = Selected ? Pal.Rule : Pal.Chassis;
        }
        else if (K == Kind.Primary)
        {
            fill = down ? Pal.YellowPress : hover ? Pal.YellowHot : Pal.Yellow;
            fg = Pal.InkDark;
            border = fill;
        }
        else if (K == Kind.Danger)
        {
            fill = down ? Color.FromArgb(0x3A, 0x1D, 0x17) : hover ? Pal.RustFill : Pal.Bg;
            fg = Pal.Rust;
            border = Pal.Rust;
        }
        else if (hover || down)
        {
            fill = down ? Pal.Recess : Color.FromArgb(0x23, 0x27, 0x20);
            border = Pal.Cream;
        }

        if (!Enabled)
        {
            fill = Pal.Chassis;
            fg = Color.FromArgb(0x55, 0x58, 0x4D);
            border = Pal.Rule;
        }

        using (var b = new SolidBrush(fill)) g.FillRectangle(b, 0, 0, Width, Height);
        if (K == Kind.Tab)
        {
            if (Selected)
                using (var b = new SolidBrush(Pal.Yellow)) g.FillRectangle(b, 0, Height - UI.S(3), Width, UI.S(3));
        }
        else
        {
            using (var p = new Pen(border, Math.Max(1, UI.S(1)))) g.DrawRectangle(p, r);
        }

        if (Enabled && K == Kind.Primary)
        {
            var inner = new Rectangle(UI.S(3), UI.S(3), Width - 1 - UI.S(6), Height - 1 - UI.S(6));
            UI.DrawCornerTicks(g, inner, Pal.InkDark, UI.S(5));
        }
        else if (Enabled && hover && K != Kind.Tab)
        {
            UI.DrawCornerTicks(g, r, K == Kind.Danger ? Pal.Rust : Pal.Yellow, UI.S(6));
        }

        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine
            | (ShowKeyboardCues ? 0 : TextFormatFlags.HidePrefix);
        TextRenderer.DrawText(g, Text, Font, new Rectangle(0, 0, Width, Height), fg, flags);

        if (Focused && ShowFocusCues && K != Kind.Tab)
        {
            using (var p = new Pen(Pal.Phosphor, Math.Max(2, UI.S(2))))
                g.DrawRectangle(p, UI.S(2), UI.S(2), Width - 1 - UI.S(4), Height - 1 - UI.S(4));
        }
    }
}

class ArdaMenuRenderer : ToolStripProfessionalRenderer
{
    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
    {
        using (var b = new SolidBrush(Pal.Recess))
            e.Graphics.FillRectangle(b, e.AffectedBounds);
    }

    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e)
    {
        var g = e.Graphics;
        var r = new Rectangle(0, 0, e.AffectedBounds.Width - 1, e.AffectedBounds.Height - 1);
        using (var p = new Pen(Pal.RuleBright, 1))
            g.DrawRectangle(p, r);
        using (var b = new SolidBrush(Pal.Yellow))
            g.FillRectangle(b, 0, 0, e.AffectedBounds.Width, Math.Max(2, UI.S(2)));
    }

    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
    {
        var g = e.Graphics;
        var rect = new Rectangle(1, 0, e.Item.Width - 2, e.Item.Height);
        if (e.Item.Selected)
        {
            using (var b = new SolidBrush(Color.FromArgb(0x24, 0x29, 0x1F)))
                g.FillRectangle(b, rect);
            using (var b = new SolidBrush(Pal.Yellow))
                g.FillRectangle(b, 1, 0, Math.Max(2, UI.S(3)), e.Item.Height);
        }
        else
        {
            using (var b = new SolidBrush(Pal.Recess))
                g.FillRectangle(b, rect);
        }
    }

    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
    {
        var mi = e.Item as ToolStripMenuItem;
        Color fg = (e.Item.Selected || (mi != null && mi.Checked)) ? Pal.Yellow : Pal.Cream;
        var flags = TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix;
        TextRenderer.DrawText(e.Graphics, e.Text, e.TextFont, e.TextRectangle, fg, flags);
    }
}

class PtLangButton : Control
{
    public event Action<string> LanguageChanged;
    bool hover, open;
    readonly ContextMenuStrip menu;

    public PtLangButton()
    {
        Font = UI.Body(8.5f);
        Cursor = Cursors.Hand;
        TabStop = true;
        AccessibleRole = AccessibleRole.DropList;
        SetStyle(ControlStyles.Selectable | ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);

        menu = new ContextMenuStrip
        {
            Renderer = new ArdaMenuRenderer(),
            ShowImageMargin = false,
            ShowCheckMargin = false,
            BackColor = Pal.Recess,
            ForeColor = Pal.Cream,
            Font = UI.Body(8.5f),
            Padding = new Padding(0, UI.S(3), 0, UI.S(2))
        };
        foreach (var code in Loc.SupportedLanguages)
        {
            string c = code;
            bool isCurrent = c == Loc.Lang;
            var item = new ToolStripMenuItem((isCurrent ? "\u25CF  " : "    ") + Loc.DisplayName(c))
            {
                Tag = c,
                Checked = isCurrent,
                Padding = new Padding(UI.S(8), UI.S(4), UI.S(14), UI.S(4))
            };
            item.Click += delegate
            {
                if (c != Loc.Lang && LanguageChanged != null) LanguageChanged(c);
            };
            menu.Items.Add(item);
        }
        menu.Opened += delegate { open = true; Invalidate(); };
        menu.Closed += delegate { open = false; Invalidate(); };

        MouseEnter += delegate { hover = true; Invalidate(); };
        MouseLeave += delegate { hover = false; Invalidate(); };
        GotFocus += delegate { Invalidate(); };
        LostFocus += delegate { Invalidate(); };
        Click += delegate { OpenMenu(); };
        KeyDown += delegate (object s, KeyEventArgs ke)
        {
            if (ke.KeyCode == Keys.Space || ke.KeyCode == Keys.Enter || ke.KeyCode == Keys.Down)
            {
                OpenMenu();
                ke.Handled = true;
            }
        };
    }

    void OpenMenu()
    {
        if (!Enabled) return;
        Focus();
        menu.MinimumSize = new Size(Width, 0);
        menu.Show(this, new Point(0, Height + 1));
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.None;
        var r = new Rectangle(0, 0, Width - 1, Height - 1);

        Color fill = !Enabled ? Pal.Chassis : (open ? Pal.Bg : (hover ? Color.FromArgb(0x22, 0x26, 0x1E) : Pal.Recess));
        Color border = !Enabled ? Pal.Rule : ((hover || open || Focused) ? Pal.Yellow : Pal.RuleBright);
        Color fg = !Enabled ? Color.FromArgb(0x55, 0x58, 0x4D) : Pal.Cream;

        using (var b = new SolidBrush(fill)) g.FillRectangle(b, 0, 0, Width, Height);
        using (var p = new Pen(border, Math.Max(1, UI.S(1)))) g.DrawRectangle(p, r);
        if (Enabled && (hover || open))
            UI.DrawCornerTicks(g, r, Pal.Yellow, UI.S(4));

        g.SmoothingMode = SmoothingMode.AntiAlias;
        int dot = UI.S(5);
        int dotX = UI.S(9);
        int dotY = (Height - dot) / 2;
        using (var b = new SolidBrush(Enabled ? Pal.Yellow : Pal.Muted))
            g.FillEllipse(b, dotX, dotY, dot, dot);

        int textX = dotX + dot + UI.S(7);
        int chevW = UI.S(10);
        int chevX = Width - UI.S(16);
        var textRect = new Rectangle(textX, 0, Math.Max(0, chevX - textX - UI.S(4)), Height);
        TextRenderer.DrawText(g, Loc.DisplayName(Loc.Lang), Font, textRect, fg,
            TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);

        int cy = Height / 2;
        Color chevCol = !Enabled ? Pal.Muted : ((hover || open) ? Pal.Yellow : Pal.Muted);
        using (var p = new Pen(chevCol, Math.Max(1.2f, UI.Px * 1.4f)))
        {
            var pts = new Point[]
            {
                new Point(chevX, cy - UI.S(2)),
                new Point(chevX + chevW / 2, cy + UI.S(3)),
                new Point(chevX + chevW, cy - UI.S(2))
            };
            g.DrawLines(p, pts);
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing && menu != null) menu.Dispose();
        base.Dispose(disposing);
    }
}

class KeyBindButton : Control
{
    string keyName = "";
    bool listening;
    bool hover;
    public bool AllowEmpty;
    public Func<string, string> FormatLabel;

    public string KeyName
    {
        get { return keyName; }
        set { keyName = value ?? ""; Invalidate(); }
    }

    public bool Listening
    {
        get { return listening; }
        set { listening = value; Invalidate(); }
    }

    public KeyBindButton()
    {
        Cursor = Cursors.Hand;
        TabStop = true;
        Font = UI.Mono(8.5f, true);
        AccessibleRole = AccessibleRole.PushButton;
        SetStyle(ControlStyles.Selectable | ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        MouseEnter += delegate { hover = true; Invalidate(); };
        MouseLeave += delegate { hover = false; Invalidate(); };
        GotFocus += delegate { Invalidate(); };
        LostFocus += delegate { Invalidate(); };
        KeyDown += delegate (object s, KeyEventArgs ke)
        {
            if (!listening && (ke.KeyCode == Keys.Space || ke.KeyCode == Keys.Enter))
            {
                OnClick(EventArgs.Empty);
                ke.Handled = true;
            }
        };
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.None;
        var r = new Rectangle(0, 0, Width - 1, Height - 1);

        if (listening)
        {
            using (var b = new SolidBrush(Color.FromArgb(0x2A, 0x24, 0x10))) g.FillRectangle(b, 0, 0, Width, Height);
            using (var p = new Pen(Pal.Yellow, Math.Max(2, UI.S(2)))) g.DrawRectangle(p, UI.S(1), UI.S(1), Width - UI.S(2), Height - UI.S(2));
            UI.DrawCornerTicks(g, r, Pal.YellowHot, UI.S(5));
            string prompt = Width < UI.S(190)
                ? Loc.T("hotkeys.press_short")
                : Loc.T("hotkeys.press_full");
            using (var f = UI.Mono(8f, true))
                TextRenderer.DrawText(g, prompt, f, new Rectangle(UI.S(4), 0, Width - UI.S(8), Height), Pal.YellowHot,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            return;
        }

        if (keyName.Length == 0 && AllowEmpty)
        {
            Color fill = !Enabled ? Pal.Chassis : (hover ? Color.FromArgb(0x1B, 0x1E, 0x18) : Pal.Bg);
            Color border = !Enabled ? Pal.Rule : (hover ? Pal.Yellow : Pal.Rule);
            Color fg = hover && Enabled ? Pal.Cream : Pal.Muted;
            using (var b = new SolidBrush(fill)) g.FillRectangle(b, 0, 0, Width, Height);
            using (var p = new Pen(border, 1) { DashStyle = DashStyle.Dash }) g.DrawRectangle(p, r);
            using (var f = UI.Mono(8f, false))
                TextRenderer.DrawText(g, Loc.T("hotkeys.add_secondary"), f, new Rectangle(UI.S(4), 0, Width - UI.S(8), Height), fg,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            return;
        }

        Color kFill = !Enabled ? Pal.Chassis : (hover ? Color.FromArgb(0x1F, 0x23, 0x1C) : Pal.Recess);
        Color kBorder = !Enabled ? Pal.Rule : ((hover || Focused) ? Pal.Yellow : Pal.RuleBright);
        Color kFg = !Enabled ? Color.FromArgb(0x55, 0x58, 0x4D) : (hover ? Pal.Yellow : Pal.Cream);
        using (var b = new SolidBrush(kFill)) g.FillRectangle(b, 0, 0, Width, Height);
        if (Enabled)
        {
            using (var b = new SolidBrush(Color.FromArgb(0x2C, 0x30, 0x26)))
                g.FillRectangle(b, 1, Height - UI.S(3), Width - 2, UI.S(2));
        }
        using (var p = new Pen(kBorder, Math.Max(1, UI.S(1)))) g.DrawRectangle(p, r);
        if (Enabled && hover)
            UI.DrawCornerTicks(g, r, Pal.Yellow, UI.S(4));

        string label = FormatLabel != null ? FormatLabel(keyName) : keyName;
        TextRenderer.DrawText(g, label, Font, new Rectangle(UI.S(6), 0, Width - UI.S(12), Height - UI.S(1)), kFg,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
    }
}

class ArdaHeader : Control
{
    public string Version = "";
    public string StatusTag = "STANDBY";
    public Color StatusColor = Pal.Yellow;

    public ArdaHeader()
    {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;

        using (var b = new SolidBrush(Pal.Chassis)) g.FillRectangle(b, ClientRectangle);

        // Subtle CRT horizontal scanline texture
        using (var p = new Pen(Color.FromArgb(14, 255, 255, 240), 1))
        {
            int step = Math.Max(3, UI.S(4));
            for (int y = 0; y < Height - UI.S(6); y += step)
                g.DrawLine(p, 0, y, Width, y);
        }

        // Left vertical Olympic Exclusion Zone caution hazard stripe
        int stripeW = UI.S(11);
        var stripeRect = new Rectangle(0, 0, stripeW, Height - UI.S(5));
        using (var b = new SolidBrush(Pal.Yellow)) g.FillRectangle(b, stripeRect);
        var prevClip = g.Clip;
        g.SetClip(stripeRect);
        using (var p = new Pen(Pal.InkDark, UI.S(5)))
        {
            int step = UI.S(13);
            for (int y = -stripeW; y < Height + stripeW; y += step)
                g.DrawLine(p, -UI.S(2), y, stripeW + UI.S(2), y + stripeW);
        }
        g.Clip = prevClip;

        int padX = stripeW + UI.S(18);

        // Slash-prefixed Pacific Drive title ("/PACIFIC TOGETHER")
        using (var fTitle = UI.Head(22f, true))
        {
            var slashSz = TextRenderer.MeasureText(g, "/", fTitle, Size.Empty, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "/", fTitle, new Point(padX, UI.S(12)), Pal.Yellow, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "PACIFIC TOGETHER", fTitle, new Point(padX + slashSz.Width + UI.S(2), UI.S(12)), Pal.Cream, TextFormatFlags.NoPadding);
        }

        using (var fSub = UI.Mono(8.5f, false))
        {
            string sub = Loc.T("header.subtitle");
            TextRenderer.DrawText(g, sub, fSub, new Point(padX + UI.S(2), UI.S(56)), Pal.Muted, TextFormatFlags.NoPadding);
        }

        // Right-side ARC telemetry badge
        string verText = string.IsNullOrEmpty(Version) ? "CO-OP BUILD" : "BUILD " + Version.ToUpperInvariant();
        string subText = "PROTO 14  //  " + StatusTag;
        using (var fBadge = UI.Code(9.5f, true))
        using (var fSmall = UI.Mono(8f, false))
        {
            var s1 = TextRenderer.MeasureText(g, verText, fBadge, Size.Empty, TextFormatFlags.NoPadding);
            var s2 = TextRenderer.MeasureText(g, subText, fSmall, Size.Empty, TextFormatFlags.NoPadding);
            int boxW = Math.Max(s1.Width + UI.S(18), s2.Width) + UI.S(22);
            int boxH = UI.S(50);
            var box = new Rectangle(Width - UI.S(22) - boxW, UI.S(17), boxW, boxH);

            using (var b = new SolidBrush(Pal.Recess)) g.FillRectangle(b, box);
            using (var p = new Pen(Pal.RuleBright, 1)) g.DrawRectangle(p, box);
            UI.DrawCornerTicks(g, box, Pal.Yellow, UI.S(6));

            // Glowing status LED
            int led = UI.S(8);
            var ledRect = new Rectangle(box.X + UI.S(10), box.Y + UI.S(11), led, led);
            using (var glow = new SolidBrush(Color.FromArgb(65, StatusColor)))
                g.FillEllipse(glow, ledRect.X - UI.S(2), ledRect.Y - UI.S(2), led + UI.S(4), led + UI.S(4));
            using (var b = new SolidBrush(StatusColor)) g.FillEllipse(b, ledRect);

            TextRenderer.DrawText(g, verText, fBadge, new Point(box.X + UI.S(24), box.Y + UI.S(8)), Pal.Cream, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, subText, fSmall, new Point(box.X + UI.S(10), box.Y + UI.S(29)), StatusColor, TextFormatFlags.NoPadding);
        }

        // Bottom crisp rule + Pacific Drive dashed highway line
        using (var p = new Pen(Pal.Rule, 1)) g.DrawLine(p, 0, Height - UI.S(5), Width, Height - UI.S(5));
        using (var p = new Pen(Pal.Yellow, Math.Max(2, UI.S(3))) { DashPattern = new float[] { 6f, 3f } })
            g.DrawLine(p, 0, Height - UI.S(2), Width, Height - UI.S(2));
    }
}

enum DiagState { Missing, Ok, Warn }

class DiagStrip : Control
{
    public struct Slot
    {
        public string Title;
        public string Value;
        public DiagState State;
    }

    public Slot[] Slots = new Slot[4];

    public DiagStrip()
    {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        Slots[0] = new Slot { Title = "GAME BINARY", Value = "NOT FOUND", State = DiagState.Missing };
        Slots[1] = new Slot { Title = "UE4SS + LUA", Value = "NOT INSTALLED", State = DiagState.Missing };
        Slots[2] = new Slot { Title = "NATIVE C++", Value = "NOT INSTALLED", State = DiagState.Missing };
        Slots[3] = new Slot { Title = "PACIFICTOGETHER.PAK", Value = "NOT INSTALLED", State = DiagState.Missing };
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var b = new SolidBrush(Pal.Bg)) g.FillRectangle(b, ClientRectangle);

        int gap = UI.S(8);
        int count = Slots.Length;
        int cellW = (Width - gap * (count - 1)) / count;

        using (var fTitle = UI.Mono(7.5f, false))
        using (var fVal = UI.Mono(8.5f, true))
        {
            for (int i = 0; i < count; i++)
            {
                int x = i * (cellW + gap);
                int w = (i == count - 1) ? (Width - x - 1) : (cellW - 1);
                var r = new Rectangle(x, 0, w, Height - 1);
                var s = Slots[i];

                Color accent = s.State == DiagState.Ok ? Pal.Phosphor : s.State == DiagState.Warn ? Pal.Yellow : Pal.Muted;
                Color border = s.State == DiagState.Ok ? Color.FromArgb(0x2E, 0x5A, 0x45)
                             : s.State == DiagState.Warn ? Color.FromArgb(0x6E, 0x59, 0x1A) : Pal.Rule;

                using (var b = new SolidBrush(Pal.Chassis)) g.FillRectangle(b, r);
                using (var p = new Pen(border, 1)) g.DrawRectangle(p, r);
                using (var b = new SolidBrush(s.State == DiagState.Missing ? Pal.Rule : accent))
                    g.FillRectangle(b, r.X, r.Y, r.Width + 1, UI.S(2));

                int led = UI.S(6);
                var ledR = new Rectangle(r.X + UI.S(9), r.Y + UI.S(11), led, led);
                using (var b = new SolidBrush(accent)) g.FillEllipse(b, ledR);

                TextRenderer.DrawText(g, s.Title, fTitle, new Point(r.X + UI.S(20), r.Y + UI.S(7)), Pal.Muted, TextFormatFlags.NoPadding);
                TextRenderer.DrawText(g, s.Value, fVal, new Point(r.X + UI.S(9), r.Y + UI.S(24)), accent, TextFormatFlags.NoPadding);
            }
        }
    }
}

class FramedBox : Panel
{
    public Color BorderColor = Pal.RuleBright;
    public FramedBox()
    {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = Pal.Recess;
    }
    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        using (var p = new Pen(BorderColor, 1))
            e.Graphics.DrawRectangle(p, 0, 0, Width - 1, Height - 1);
    }
}

class App : Form
{
    static string baseDir = AppDomain.CurrentDomain.BaseDirectory;
    static string Script { get { return Path.Combine(baseDir, "install.ps1"); } }
    static string Settings
    {
        get
        {
            string appData = Environment.GetEnvironmentVariable("APPDATA");
            if (string.IsNullOrWhiteSpace(appData))
                appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return Path.Combine(appData, @"PacificTogether\launcher.txt");
        }
    }
    const string GameBinary = @"PenDriverPro\Binaries\Win64";

    static bool langForced;
    static string pendingFolder;
    static string[] pendingHotkeys;
    static string pendingBackupDir;
    const string DefaultBackupDir = "";

    static readonly string[] BindNames =
    {
        "rescue", "unstick", "ping", "heal", "revive", "giveup",
        "gesture_wave", "gesture_come", "gesture_point"
    };
    static readonly string[] BindDefaults =
    {
        "F9", "F8,End", "ThumbMouseButton,ThumbMouseButton2", "H", "E", "R", "J", "K", "L"
    };
    const int MaxBinds = 2;
    static readonly string[] DigitKeys = { "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" };
    static readonly string[] NumPadKeys = { "NumPadZero", "NumPadOne", "NumPadTwo", "NumPadThree", "NumPadFour", "NumPadFive", "NumPadSix", "NumPadSeven", "NumPadEight", "NumPadNine" };
    static readonly Dictionary<string, string> KnownKeys = BuildKnownKeys();
    static readonly Dictionary<string, int> KnownVks = BuildKnownVks();

    static Dictionary<string, string> BuildKnownKeys()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        Action<string> add = k => { map[k] = k; };
        for (int i = 1; i <= 12; i++) add("F" + i);
        for (char c = 'A'; c <= 'Z'; c++) add(c.ToString());
        foreach (var k in DigitKeys) add(k);
        foreach (var k in NumPadKeys) add(k);
        foreach (var k in new[] {
            "MiddleMouseButton", "ThumbMouseButton", "ThumbMouseButton2", "LeftMouseButton", "RightMouseButton",
            "SpaceBar", "Tab", "BackSpace", "Enter", "Escape", "Insert", "Delete", "Home", "End", "PageUp", "PageDown",
            "Up", "Down", "Left", "Right", "LeftShift", "RightShift", "LeftControl", "RightControl", "LeftAlt", "RightAlt",
            "CapsLock", "Pause", "ScrollLock", "Tilde", "Hyphen", "Equals", "LeftBracket", "RightBracket", "Backslash",
            "Semicolon", "Apostrophe", "Comma", "Period", "Slash", "Multiply", "Add", "Subtract", "Decimal", "Divide"
        }) add(k);
        return map;
    }

    static Dictionary<string, int> BuildKnownVks()
    {
        var map = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        for (int i = 1; i <= 12; i++) map["F" + i] = 0x70 + (i - 1);
        for (char c = 'A'; c <= 'Z'; c++) map[c.ToString()] = (int)c;
        for (int i = 0; i < DigitKeys.Length; i++) map[DigitKeys[i]] = 0x30 + i;
        for (int i = 0; i < NumPadKeys.Length; i++) map[NumPadKeys[i]] = 0x60 + i;
        map["SpaceBar"] = 0x20; map["Tab"] = 0x09; map["BackSpace"] = 0x08; map["Enter"] = 0x0D; map["Escape"] = 0x1B;
        map["Insert"] = 0x2D; map["Delete"] = 0x2E; map["Home"] = 0x24; map["End"] = 0x23;
        map["PageUp"] = 0x21; map["PageDown"] = 0x22;
        map["Left"] = 0x25; map["Up"] = 0x26; map["Right"] = 0x27; map["Down"] = 0x28;
        map["CapsLock"] = 0x14; map["Pause"] = 0x13; map["ScrollLock"] = 0x91;
        map["Tilde"] = 0xC0; map["Hyphen"] = 0xBD; map["Equals"] = 0xBB;
        map["LeftBracket"] = 0xDB; map["RightBracket"] = 0xDD; map["Backslash"] = 0xDC;
        map["Semicolon"] = 0xBA; map["Apostrophe"] = 0xDE; map["Comma"] = 0xBC; map["Period"] = 0xBE; map["Slash"] = 0xBF;
        map["Multiply"] = 0x6A; map["Add"] = 0x6B; map["Subtract"] = 0x6D; map["Decimal"] = 0x6E; map["Divide"] = 0x6F;
        return map;
    }

    public static void ForceLanguage(string lang)
    {
        string norm = Loc.Normalize(lang);
        if (norm != null) { Loc.Lang = norm; langForced = true; }
    }

    public bool Restart;
    public int RestartTab;

    readonly ArdaHeader header;
    readonly PtButton tabInstall, tabHotkeys, tabSettings;
    readonly PtLangButton langButton;
    readonly Panel installPage, hotkeysPage, settingsPage;
    readonly DiagStrip diag;
    readonly FramedBox folderFrame;
    readonly TextBox folder, output;
    readonly Label state, consoleStatus;
    readonly PtButton browse, install, uninstall, openDir;
    readonly KeyBindButton[] hotkeyPrimary = new KeyBindButton[BindNames.Length];
    readonly KeyBindButton[] hotkeySecondary = new KeyBindButton[BindNames.Length];
    readonly PtButton[] hotkeyClearSecondary = new PtButton[BindNames.Length];
    readonly string[] actionLabels;
    readonly Label[] hotkeyStates = new Label[BindNames.Length];
    readonly Label hotkeyStatus;
    readonly PtButton saveHotkeys, checkHotkeys, resetHotkeys;
    readonly FramedBox backupFrame;
    readonly TextBox backupDir;
    readonly PtButton browseBackup, openBackup, saveSettingsBtn, resetBackup;
    readonly Label settingsStatus;
    string savedBackupDir = DefaultBackupDir;
    string[] savedHotkeys = (string[])BindDefaults.Clone();
    int currentTab;
    int listeningRow = -1, listeningSlot = -1;
    KeyCaptureFilter captureFilter;
    bool busy;

    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);

    public App() : this(0) { }

    public App(int startTab)
    {
        LoadSavedLanguage();
        Text = Loc.T("window.title");
        BackColor = Pal.Bg;
        ForeColor = Pal.Cream;
        Font = UI.Body(10f);
        AutoScaleMode = AutoScaleMode.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(UI.S(760), UI.S(540));
        MinimumSize = new Size(UI.S(640), UI.S(500));

        header = new ArdaHeader { Dock = DockStyle.Top, Height = UI.S(92), Version = BundledVersion() };

        // Compact ARDA tab + language bar right below header
        var nav = new Panel { Dock = DockStyle.Top, Height = UI.S(38), BackColor = Pal.Chassis, Padding = new Padding(UI.S(22), 0, UI.S(22), 1) };
        nav.Paint += delegate (object s, PaintEventArgs pe)
        {
            using (var p = new Pen(Pal.Rule, 1)) pe.Graphics.DrawLine(p, 0, nav.Height - 1, nav.Width, nav.Height - 1);
        };
        var navLeft = new FlowLayoutPanel { Dock = DockStyle.Left, Width = UI.S(430), BackColor = Pal.Chassis, WrapContents = false, Margin = new Padding(0), Padding = new Padding(0) };
        tabInstall = new PtButton(Loc.T("tab.install"), Kind.Tab) { Width = UI.S(128), Height = UI.S(37), Margin = new Padding(0, 0, UI.S(6), 0) };
        tabHotkeys = new PtButton(Loc.T("tab.hotkeys"), Kind.Tab) { Width = UI.S(128), Height = UI.S(37), Margin = new Padding(0, 0, UI.S(6), 0) };
        tabSettings = new PtButton(Loc.T("tab.settings"), Kind.Tab) { Width = UI.S(128), Height = UI.S(37), Margin = new Padding(0) };
        tabInstall.Click += delegate { if (!busy) ShowTab(0); };
        tabHotkeys.Click += delegate { if (!busy) ShowTab(1); };
        tabSettings.Click += delegate { if (!busy) ShowTab(2); };
        navLeft.Controls.Add(tabInstall);
        navLeft.Controls.Add(tabHotkeys);
        navLeft.Controls.Add(tabSettings);

        var navRight = new FlowLayoutPanel { Dock = DockStyle.Right, AutoSize = true, FlowDirection = FlowDirection.LeftToRight, BackColor = Pal.Chassis, WrapContents = false, Padding = new Padding(0, UI.S(5), 0, 0), Margin = new Padding(0) };
        var langLbl = new Label
        {
            Text = Loc.T("nav.lang_label"), AutoSize = true,
            ForeColor = Pal.Muted, Font = UI.Mono(8.5f, true), Margin = new Padding(0, UI.S(5), UI.S(6), 0)
        };
        langButton = new PtLangButton
        {
            Width = UI.S(116), Height = UI.S(26), Margin = new Padding(0)
        };
        langButton.LanguageChanged += delegate (string next)
        {
            if (busy || next == Loc.Lang) return;
            StopListening(false);
            Loc.Lang = next;
            langForced = false;
            pendingFolder = folder.Text;
            pendingHotkeys = ReadHotkeyInputs();
            pendingBackupDir = backupDir.Text;
            SaveSettings();
            WriteConfig();
            Restart = true;
            RestartTab = currentTab;
            Close();
        };
        navRight.Controls.Add(langLbl);
        navRight.Controls.Add(langButton);
        nav.Controls.Add(navRight);
        nav.Controls.Add(navLeft);

        var contentHost = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Bg };

        // --- TAB 0: INSTALL ---
        installPage = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Bg };
        var body = new TableLayoutPanel
        {
            ColumnCount = 1, RowCount = 6, Dock = DockStyle.Fill, BackColor = Pal.Bg,
            Padding = new Padding(UI.S(22), UI.S(14), UI.S(22), UI.S(16))
        };
        body.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(52))); // Diagnostic strip
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(26))); // Path caption
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(40))); // Path input + Browse
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(28))); // Status text
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(52))); // Action buttons
        body.RowStyles.Add(new RowStyle(SizeType.Percent, 100));       // Console log

        diag = new DiagStrip { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 0, UI.S(6)) };
        body.Controls.Add(diag, 0, 0);

        var caption = new Label
        {
            Text = Loc.T("install.target_caption"),
            AutoSize = true, ForeColor = Pal.Cream, Font = UI.Mono(9f, true),
            Margin = new Padding(0, UI.S(4), 0, 0)
        };
        body.Controls.Add(caption, 0, 1);

        var pathRow = new TableLayoutPanel { ColumnCount = 2, RowCount = 1, Dock = DockStyle.Fill, Margin = new Padding(0) };
        pathRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        pathRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(118)));
        pathRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        folderFrame = new FramedBox { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), UI.S(10), UI.S(2)), Padding = new Padding(UI.S(8), UI.S(7), UI.S(8), UI.S(4)) };
        folder = new TextBox
        {
            Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, BackColor = Pal.Recess,
            ForeColor = Pal.Cream, Font = UI.Code(10f, false),
            AccessibleName = "Pacific Drive folder"
        };
        folderFrame.Controls.Add(folder);

        browse = new PtButton(Loc.T("install.browse"), Kind.Normal) { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), 0, UI.S(2)) };
        browse.Click += delegate
        {
            using (var dialog = new FolderBrowserDialog
            {
                Description = Loc.T("install.browse_desc"),
                SelectedPath = Directory.Exists(folder.Text.Trim()) ? folder.Text.Trim() : "",
                ShowNewFolderButton = false
            })
                if (dialog.ShowDialog(this) == DialogResult.OK) folder.Text = dialog.SelectedPath;
        };
        pathRow.Controls.Add(folderFrame, 0, 0);
        pathRow.Controls.Add(browse, 1, 0);
        body.Controls.Add(pathRow, 0, 2);

        state = new Label
        {
            Dock = DockStyle.Fill, ForeColor = Pal.Muted, Font = UI.Mono(8.5f, false),
            AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft
        };
        body.Controls.Add(state, 0, 3);

        var actionRow = new TableLayoutPanel { ColumnCount = 3, RowCount = 1, Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), 0, UI.S(10)) };
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(200)));
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(142)));
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        actionRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        install = new PtButton(Loc.T("install.btn_install"), Kind.Primary) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(10), 0) };
        uninstall = new PtButton(Loc.T("install.btn_uninstall"), Kind.Danger) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(10), 0) };

        var rightWrap = new Panel { Dock = DockStyle.Fill, Margin = new Padding(0) };
        openDir = new PtButton(Loc.T("install.btn_open_folder"), Kind.Normal) { Dock = DockStyle.Right, Width = UI.S(148) };
        openDir.Click += delegate
        {
            var root = GameRoot();
            if (root != null && Directory.Exists(root))
                try { Process.Start("explorer.exe", root); } catch { }
        };
        rightWrap.Controls.Add(openDir);

        actionRow.Controls.Add(install, 0, 0);
        actionRow.Controls.Add(uninstall, 1, 0);
        actionRow.Controls.Add(rightWrap, 2, 0);
        body.Controls.Add(actionRow, 0, 4);

        var consoleBox = new FramedBox { Dock = DockStyle.Fill, BorderColor = Pal.Rule, Padding = new Padding(1) };
        var consoleHeader = new Panel { Dock = DockStyle.Top, Height = UI.S(26), BackColor = Pal.Chassis, Padding = new Padding(UI.S(10), UI.S(5), UI.S(10), 0) };
        var consoleTitle = new Label
        {
            Text = Loc.T("install.console_title"),
            Dock = DockStyle.Left, AutoSize = true, ForeColor = Pal.Muted, Font = UI.Mono(8f, true)
        };
        consoleStatus = new Label
        {
            Text = "IDLE", Dock = DockStyle.Right, AutoSize = true, ForeColor = Pal.Yellow, Font = UI.Mono(8f, true)
        };
        consoleHeader.Controls.Add(consoleTitle);
        consoleHeader.Controls.Add(consoleStatus);

        var outputWrap = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Recess, Padding = new Padding(UI.S(10), UI.S(8), UI.S(6), UI.S(6)) };
        output = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.None,
            BackColor = Pal.Recess, ForeColor = Pal.ConsoleText, BorderStyle = BorderStyle.None,
            Font = UI.Mono(9f, false), Margin = new Padding(0), AccessibleName = "Installer output",
            Text = Loc.T("install.console_ready")
        };
        outputWrap.Controls.Add(output);
        consoleBox.Controls.Add(outputWrap);
        consoleBox.Controls.Add(consoleHeader);
        body.Controls.Add(consoleBox, 0, 5);
        installPage.Controls.Add(body);

        // --- TAB 1: HOTKEYS ---
        hotkeysPage = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Bg, Visible = false };
        var hkBody = new TableLayoutPanel
        {
            ColumnCount = 1, RowCount = 4, Dock = DockStyle.Fill, BackColor = Pal.Bg,
            Padding = new Padding(UI.S(22), UI.S(12), UI.S(22), UI.S(14))
        };
        hkBody.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        hkBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(34))); // intro note
        hkBody.RowStyles.Add(new RowStyle(SizeType.Percent, 100));       // 9 keybind rows
        hkBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(24))); // status
        hkBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(40))); // buttons

        var hkNote = new Label
        {
            Text = Loc.T("hotkeys.note"),
            Dock = DockStyle.Fill, ForeColor = Pal.Muted, Font = UI.Body(8.5f), TextAlign = ContentAlignment.MiddleLeft
        };
        hkBody.Controls.Add(hkNote, 0, 0);

        var grid = new TableLayoutPanel
        {
            ColumnCount = 3, RowCount = BindNames.Length, Dock = DockStyle.Fill, BackColor = Pal.Bg,
            Margin = new Padding(0, UI.S(4), 0, UI.S(4))
        };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 36));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 52));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 12));

        actionLabels = new string[]
        {
            Loc.T("hotkeys.action_rescue"),
            Loc.T("hotkeys.action_unstick"),
            Loc.T("hotkeys.action_ping"),
            Loc.T("hotkeys.action_heal"),
            Loc.T("hotkeys.action_revive"),
            Loc.T("hotkeys.action_giveup"),
            Loc.T("hotkeys.action_gesture_wave"),
            Loc.T("hotkeys.action_gesture_come"),
            Loc.T("hotkeys.action_gesture_point")
        };

        for (int i = 0; i < BindNames.Length; i++)
        {
            int rowIdx = i;
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100f / BindNames.Length));
            var lbl = new Label
            {
                Text = actionLabels[i], Dock = DockStyle.Fill, ForeColor = Pal.Cream,
                Font = UI.Body(9f), TextAlign = ContentAlignment.MiddleLeft, Margin = new Padding(0)
            };
            var slotRow = new TableLayoutPanel
            {
                ColumnCount = 3, RowCount = 1, Dock = DockStyle.Fill, BackColor = Pal.Bg,
                Margin = new Padding(0, UI.S(2), UI.S(8), UI.S(2))
            };
            slotRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 48));
            slotRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 52));
            slotRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(26)));
            slotRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            var primaryBtn = new KeyBindButton
            {
                Dock = DockStyle.Fill,
                FormatLabel = FriendlyKeyLabel,
                Margin = new Padding(0, 0, UI.S(5), 0)
            };
            primaryBtn.Click += delegate { StartListening(rowIdx, 0); };

            var secondaryBtn = new KeyBindButton
            {
                Dock = DockStyle.Fill,
                AllowEmpty = true,
                FormatLabel = FriendlyKeyLabel,
                Margin = new Padding(0, 0, UI.S(4), 0)
            };
            secondaryBtn.Click += delegate { StartListening(rowIdx, 1); };

            var clearBtn = new PtButton("\u00D7", Kind.Normal)
            {
                Dock = DockStyle.Fill,
                Margin = new Padding(0),
                Font = UI.Mono(9.5f, true)
            };
            clearBtn.Click += delegate
            {
                if (busy) return;
                StopListening(false);
                hotkeySecondary[rowIdx].KeyName = "";
                hotkeyClearSecondary[rowIdx].Enabled = false;
                CheckHotkeyConflicts();
                hotkeyStatus.ForeColor = Pal.Muted;
                hotkeyStatus.Text = Loc.T("hotkeys.status_secondary_cleared");
            };

            hotkeyPrimary[i] = primaryBtn;
            hotkeySecondary[i] = secondaryBtn;
            hotkeyClearSecondary[i] = clearBtn;
            SetHotkeyValue(i, BindDefaults[i]);

            slotRow.Controls.Add(primaryBtn, 0, 0);
            slotRow.Controls.Add(secondaryBtn, 1, 0);
            slotRow.Controls.Add(clearBtn, 2, 0);

            grid.Controls.Add(lbl, 0, i);
            grid.Controls.Add(slotRow, 1, i);

            var st = new Label
            {
                Text = "—", Dock = DockStyle.Fill, ForeColor = Pal.Muted,
                Font = UI.Mono(8f, true), TextAlign = ContentAlignment.MiddleLeft, Margin = new Padding(0)
            };
            hotkeyStates[i] = st;
            grid.Controls.Add(st, 2, i);
        }
        hkBody.Controls.Add(grid, 0, 1);

        hotkeyStatus = new Label
        {
            Dock = DockStyle.Fill, ForeColor = Pal.Muted, Font = UI.Mono(8.5f, false),
            AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft
        };
        hkBody.Controls.Add(hotkeyStatus, 0, 2);

        var hkBtns = new FlowLayoutPanel { Dock = DockStyle.Fill, BackColor = Pal.Bg, WrapContents = false, Margin = new Padding(0, UI.S(4), 0, 0) };
        saveHotkeys = new PtButton(Loc.T("hotkeys.btn_save"), Kind.Primary) { Width = UI.S(165), Height = UI.S(34), Margin = new Padding(0, 0, UI.S(10), 0) };
        checkHotkeys = new PtButton(Loc.T("hotkeys.btn_check"), Kind.Normal) { Width = UI.S(165), Height = UI.S(34), Margin = new Padding(0, 0, UI.S(10), 0) };
        resetHotkeys = new PtButton(Loc.T("hotkeys.btn_reset"), Kind.Normal) { Width = UI.S(165), Height = UI.S(34), Margin = new Padding(0) };

        saveHotkeys.Click += delegate { StopListening(false); SaveHotkeysClick(); };
        checkHotkeys.Click += delegate
        {
            StopListening(false);
            string problem;
            if (!NormalizeHotkeys(out problem)) { hotkeyStatus.ForeColor = Pal.Rust; hotkeyStatus.Text = problem; return; }
            RefreshHotkeyConflicts(true);
        };
        resetHotkeys.Click += delegate
        {
            StopListening(false);
            for (int i = 0; i < BindDefaults.Length; i++) SetHotkeyValue(i, BindDefaults[i]);
            CheckHotkeyConflicts();
            hotkeyStatus.ForeColor = Pal.Muted;
            hotkeyStatus.Text = Loc.T("hotkeys.status_defaults_restored");
        };

        hkBtns.Controls.Add(saveHotkeys);
        hkBtns.Controls.Add(checkHotkeys);
        hkBtns.Controls.Add(resetHotkeys);
        hkBody.Controls.Add(hkBtns, 0, 3);
        hotkeysPage.Controls.Add(hkBody);

        // --- TAB 2: SETTINGS ---
        settingsPage = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Bg, Visible = false };
        var stBody = new TableLayoutPanel
        {
            ColumnCount = 1, RowCount = 5, Dock = DockStyle.Fill, BackColor = Pal.Bg,
            Padding = new Padding(UI.S(22), UI.S(18), UI.S(22), UI.S(16))
        };
        stBody.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        stBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(24))); // caption
        stBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(38))); // help text
        stBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(40))); // path + buttons
        stBody.RowStyles.Add(new RowStyle(SizeType.Absolute, UI.S(48))); // save/reset + status
        stBody.RowStyles.Add(new RowStyle(SizeType.Percent, 100));       // clean empty space

        var bkCaption = new Label
        {
            Text = Loc.T("settings.backup_caption"),
            AutoSize = true, ForeColor = Pal.Cream, Font = UI.Mono(9f, true),
            Margin = new Padding(0, UI.S(2), 0, 0)
        };
        stBody.Controls.Add(bkCaption, 0, 0);

        var bkNote = new Label
        {
            Text = Loc.T("settings.backup_note"),
            Dock = DockStyle.Fill, ForeColor = Pal.Muted, Font = UI.Body(8.5f),
            TextAlign = ContentAlignment.MiddleLeft
        };
        stBody.Controls.Add(bkNote, 0, 1);

        var bkRow = new TableLayoutPanel { ColumnCount = 3, RowCount = 1, Dock = DockStyle.Fill, Margin = new Padding(0) };
        bkRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        bkRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(118)));
        bkRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(98)));
        bkRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        backupFrame = new FramedBox { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), UI.S(10), UI.S(2)), Padding = new Padding(UI.S(8), UI.S(7), UI.S(8), UI.S(4)) };
        backupDir = new TextBox
        {
            Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, BackColor = Pal.Recess,
            ForeColor = Pal.Cream, Font = UI.Code(9.5f, false), Text = DefaultBackupPath() ?? DefaultBackupDir,
            AccessibleName = "Save backup folder"
        };
        backupDir.GotFocus += delegate { backupFrame.BorderColor = Pal.Yellow; backupFrame.Invalidate(); };
        backupDir.LostFocus += delegate { backupFrame.BorderColor = Pal.RuleBright; backupFrame.Invalidate(); };
        backupFrame.Controls.Add(backupDir);

        browseBackup = new PtButton(Loc.T("settings.browse"), Kind.Normal) { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), UI.S(8), UI.S(2)) };
        browseBackup.Click += delegate
        {
            string current = ResolveBackupDir(EffectiveBackupDir());
            using (var dialog = new FolderBrowserDialog
            {
                Description = Loc.T("settings.browse_desc"),
                SelectedPath = (current != null && Directory.Exists(current)) ? current : baseDir.TrimEnd('\\'),
                ShowNewFolderButton = true
            })
                if (dialog.ShowDialog(this) == DialogResult.OK) backupDir.Text = dialog.SelectedPath;
        };

        openBackup = new PtButton(Loc.T("settings.open"), Kind.Normal) { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), 0, UI.S(2)) };
        openBackup.Click += delegate
        {
            string resolved = ResolveBackupDir(EffectiveBackupDir());
            if (resolved == null)
            {
                settingsStatus.ForeColor = Pal.Rust;
                settingsStatus.Text = Loc.T("settings.err_invalid_path");
                return;
            }
            if (Directory.Exists(resolved))
            {
                try { Process.Start("explorer.exe", resolved); } catch { }
            }
            else
            {
                settingsStatus.ForeColor = Pal.Muted;
                settingsStatus.Text = Loc.T("settings.status_not_created");
            }
        };

        bkRow.Controls.Add(backupFrame, 0, 0);
        bkRow.Controls.Add(browseBackup, 1, 0);
        bkRow.Controls.Add(openBackup, 2, 0);
        stBody.Controls.Add(bkRow, 0, 2);

        var stActionRow = new TableLayoutPanel { ColumnCount = 3, RowCount = 1, Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(8), 0, UI.S(6)) };
        stActionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(175)));
        stActionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(165)));
        stActionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        stActionRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        saveSettingsBtn = new PtButton(Loc.T("settings.btn_save"), Kind.Primary) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(10), 0) };
        saveSettingsBtn.Click += delegate { SaveSettingsClick(); };

        resetBackup = new PtButton(Loc.T("settings.btn_reset"), Kind.Normal) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(12), 0) };
        resetBackup.Click += delegate
        {
            backupDir.Text = DefaultBackupPath() ?? DefaultBackupDir;
            settingsStatus.ForeColor = Pal.Muted;
            settingsStatus.Text = Loc.T("settings.status_reset");
        };

        settingsStatus = new Label
        {
            Dock = DockStyle.Fill, ForeColor = Pal.Muted, Font = UI.Mono(8.5f, false),
            AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft
        };

        stActionRow.Controls.Add(saveSettingsBtn, 0, 0);
        stActionRow.Controls.Add(resetBackup, 1, 0);
        stActionRow.Controls.Add(settingsStatus, 2, 0);
        stBody.Controls.Add(stActionRow, 0, 3);
        settingsPage.Controls.Add(stBody);

        contentHost.Controls.Add(settingsPage);
        contentHost.Controls.Add(hotkeysPage);
        contentHost.Controls.Add(installPage);

        Controls.Add(contentHost);
        Controls.Add(nav);
        Controls.Add(header);

        LoadSettings();
        if (pendingFolder != null) { folder.Text = pendingFolder; pendingFolder = null; }
        if (pendingHotkeys != null)
        {
            for (int i = 0; i < Math.Min(pendingHotkeys.Length, BindNames.Length); i++) SetHotkeyValue(i, pendingHotkeys[i]);
            pendingHotkeys = null;
        }
        if (pendingBackupDir != null) { backupDir.Text = ResolveBackupDir(pendingBackupDir) ?? pendingBackupDir; pendingBackupDir = null; }

        folder.TextChanged += delegate { RefreshState(); };
        folder.GotFocus += delegate { folderFrame.BorderColor = Pal.Yellow; folderFrame.Invalidate(); };
        folder.LostFocus += delegate { folderFrame.BorderColor = Pal.RuleBright; folderFrame.Invalidate(); };

        install.Click += delegate { Execute(false); };
        uninstall.Click += delegate
        {
            if (MessageBox.Show(this,
                Loc.T("install.confirm_uninstall"),
                Text, MessageBoxButtons.OKCancel, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.OK)
                Execute(true);
        };
        FormClosing += delegate (object sender, FormClosingEventArgs e) { if (busy) e.Cancel = true; };
        Deactivate += delegate { StopListening(false); };
        FormClosed += delegate { StopListening(false); };
        Load += delegate
        {
            int v = 1;
            try { DwmSetWindowAttribute(Handle, 20, ref v, 4); } catch { }
            if (currentTab == 1) RefreshHotkeyConflicts(true);
        };

        ShowTab(startTab == 1 ? 1 : (startTab == 2 ? 2 : 0));
        RefreshState();
    }

    void ShowTab(int idx)
    {
        int next = (idx >= 0 && idx <= 2) ? idx : 0;
        if (next != 1) StopListening(false);
        currentTab = next;
        installPage.Visible = currentTab == 0;
        hotkeysPage.Visible = currentTab == 1;
        settingsPage.Visible = currentTab == 2;
        tabInstall.Selected = currentTab == 0;
        tabHotkeys.Selected = currentTab == 1;
        tabSettings.Selected = currentTab == 2;
        tabInstall.Invalidate();
        tabHotkeys.Invalidate();
        tabSettings.Invalidate();
        if (currentTab == 1 && IsHandleCreated)
            RefreshHotkeyConflicts(true);
        if (currentTab == 2 && backupDir != null)
        {
            backupDir.SelectionStart = 0;
            backupDir.SelectionLength = 0;
        }
    }

    static string FriendlyKeyLabel(string ueKey)
    {
        if (string.IsNullOrEmpty(ueKey)) return "";
        switch (ueKey)
        {
            case "ThumbMouseButton": return Loc.T("key.mouse4");
            case "ThumbMouseButton2": return Loc.T("key.mouse5");
            case "MiddleMouseButton": return Loc.T("key.middle_mouse");
            case "LeftMouseButton": return Loc.T("key.left_mouse");
            case "RightMouseButton": return Loc.T("key.right_mouse");
            case "SpaceBar": return Loc.T("key.space");
            case "BackSpace": return "Backspace";
            case "LeftShift": return "L-Shift";
            case "RightShift": return "R-Shift";
            case "LeftControl": return "L-Ctrl";
            case "RightControl": return "R-Ctrl";
            case "LeftAlt": return "L-Alt";
            case "RightAlt": return "R-Alt";
            case "Tilde": return "`";
            case "Hyphen": return "-";
            case "Equals": return "=";
            case "LeftBracket": return "[";
            case "RightBracket": return "]";
            case "Backslash": return "\\";
            case "Semicolon": return ";";
            case "Apostrophe": return "'";
            case "Comma": return ",";
            case "Period": return ".";
            case "Slash": return "/";
            case "Multiply": return "Num *";
            case "Add": return "Num +";
            case "Subtract": return "Num -";
            case "Decimal": return "Num .";
            case "Divide": return "Num /";
        }
        int d = Array.IndexOf(DigitKeys, ueKey);
        if (d >= 0) return d.ToString(CultureInfo.InvariantCulture);
        int nd = Array.IndexOf(NumPadKeys, ueKey);
        if (nd >= 0) return "Num " + nd.ToString(CultureInfo.InvariantCulture);
        return ueKey;
    }

    static string VkToUeKey(int vk, int lParam)
    {
        bool ext = ((lParam >> 24) & 1) != 0;
        int scan = (lParam >> 16) & 0xFF;
        if (vk == 0x10) return scan == 0x36 ? "RightShift" : "LeftShift";
        if (vk == 0x11) return ext ? "RightControl" : "LeftControl";
        if (vk == 0x12) return ext ? "RightAlt" : "LeftAlt";
        if (vk >= 0x70 && vk <= 0x7B) return "F" + (vk - 0x6F).ToString(CultureInfo.InvariantCulture);
        if (vk >= 0x41 && vk <= 0x5A) return ((char)vk).ToString();
        if (vk >= 0x30 && vk <= 0x39) return DigitKeys[vk - 0x30];
        if (vk >= 0x60 && vk <= 0x69) return NumPadKeys[vk - 0x60];
        foreach (var kv in KnownVks)
        {
            if (kv.Value == vk && !kv.Key.Equals("Escape", StringComparison.OrdinalIgnoreCase))
                return kv.Key;
        }
        return null;
    }

    KeyBindButton ActiveListeningControl()
    {
        if (listeningRow < 0 || listeningRow >= BindNames.Length) return null;
        return listeningSlot == 1 ? hotkeySecondary[listeningRow] : hotkeyPrimary[listeningRow];
    }

    void StartListening(int row, int slot)
    {
        if (busy) return;
        if (listeningRow == row && listeningSlot == slot)
        {
            StopListening(true);
            return;
        }
        if (listeningRow >= 0) StopListening(false);
        listeningRow = row;
        listeningSlot = slot;
        var btn = ActiveListeningControl();
        if (btn != null) { btn.Listening = true; btn.Focus(); }
        captureFilter = new KeyCaptureFilter(this);
        Application.AddMessageFilter(captureFilter);
        hotkeyStatus.ForeColor = Pal.Yellow;
        hotkeyStatus.Text = Loc.F("hotkeys.status_press_to_bind", actionLabels[row]);
    }

    void StopListening(bool showCancelled)
    {
        if (listeningRow < 0 && captureFilter == null) return;
        var btn = ActiveListeningControl();
        if (btn != null) btn.Listening = false;
        listeningRow = -1;
        listeningSlot = -1;
        if (captureFilter != null)
        {
            Application.RemoveMessageFilter(captureFilter);
            captureFilter = null;
        }
        if (showCancelled)
        {
            hotkeyStatus.ForeColor = Pal.Muted;
            hotkeyStatus.Text = Loc.T("hotkeys.status_cancelled");
        }
    }

    void ApplyCapturedKey(string ueKey)
    {
        int row = listeningRow;
        int slot = listeningSlot;
        StopListening(false);
        if (row < 0 || row >= BindNames.Length) return;

        for (int r = 0; r < BindNames.Length; r++)
        {
            if (!(r == row && slot == 0) && hotkeyPrimary[r].KeyName.Equals(ueKey, StringComparison.OrdinalIgnoreCase))
            {
                hotkeyStatus.ForeColor = Pal.Rust;
                hotkeyStatus.Text = Loc.F("hotkeys.status_already_bound", FriendlyKeyLabel(ueKey), actionLabels[r]);
                return;
            }
            if (!(r == row && slot == 1) && hotkeySecondary[r].KeyName.Equals(ueKey, StringComparison.OrdinalIgnoreCase))
            {
                hotkeyStatus.ForeColor = Pal.Rust;
                hotkeyStatus.Text = Loc.F("hotkeys.status_already_bound", FriendlyKeyLabel(ueKey), actionLabels[r]);
                return;
            }
        }

        if (slot == 1) hotkeySecondary[row].KeyName = ueKey;
        else hotkeyPrimary[row].KeyName = ueKey;
        if (hotkeyClearSecondary[row] != null)
            hotkeyClearSecondary[row].Enabled = !busy && hotkeySecondary[row].KeyName.Length > 0;

        int conflicts = CheckHotkeyConflicts();
        if (conflicts > 0 && hotkeyStates[row].ForeColor == Pal.Yellow)
        {
            hotkeyStatus.ForeColor = Pal.Yellow;
            hotkeyStatus.Text = Loc.F("hotkeys.status_bound_conflict", FriendlyKeyLabel(ueKey));
        }
        else
        {
            hotkeyStatus.ForeColor = Pal.Phosphor;
            hotkeyStatus.Text = Loc.F("hotkeys.status_bound_ok", actionLabels[row], FriendlyKeyLabel(ueKey));
        }
    }

    class KeyCaptureFilter : IMessageFilter
    {
        readonly App owner;
        public KeyCaptureFilter(App owner) { this.owner = owner; }

        public bool PreFilterMessage(ref Message m)
        {
            if (Form.ActiveForm != owner || owner.listeningRow < 0) return false;
            const int WM_KEYDOWN = 0x0100;
            const int WM_SYSKEYDOWN = 0x0104;
            const int WM_LBUTTONDOWN = 0x0201;
            const int WM_RBUTTONDOWN = 0x0204;
            const int WM_MBUTTONDOWN = 0x0207;
            const int WM_XBUTTONDOWN = 0x020B;

            if (m.Msg == WM_KEYDOWN || m.Msg == WM_SYSKEYDOWN)
            {
                int vk = (int)m.WParam & 0xFFFF;
                if (vk == 0x1B) { owner.StopListening(true); return true; }
                string ue = VkToUeKey(vk, (int)m.LParam);
                if (ue == null)
                {
                    owner.hotkeyStatus.ForeColor = Pal.Rust;
                    owner.hotkeyStatus.Text = Loc.T("hotkeys.status_unsupported_key");
                    return true;
                }
                owner.ApplyCapturedKey(ue);
                return true;
            }
            if (m.Msg == WM_MBUTTONDOWN) { owner.ApplyCapturedKey("MiddleMouseButton"); return true; }
            if (m.Msg == WM_XBUTTONDOWN)
            {
                int xb = ((int)m.WParam >> 16) & 0xFFFF;
                if (xb == 1) owner.ApplyCapturedKey("ThumbMouseButton");
                else if (xb == 2) owner.ApplyCapturedKey("ThumbMouseButton2");
                return true;
            }
            if (m.Msg == WM_RBUTTONDOWN) { owner.StopListening(true); return true; }
            if (m.Msg == WM_LBUTTONDOWN)
            {
                var active = owner.ActiveListeningControl();
                if (active != null && active.IsHandleCreated && m.HWnd == active.Handle)
                {
                    owner.StopListening(true);
                    return true;
                }
                owner.StopListening(false);
                return false;
            }
            return false;
        }
    }

    string GetHotkeyValue(int idx)
    {
        if (idx < 0 || idx >= BindNames.Length) return "";
        var parts = new List<string>();
        string p1 = (hotkeyPrimary[idx].KeyName ?? "").Trim();
        string p2 = (hotkeySecondary[idx] != null ? (hotkeySecondary[idx].KeyName ?? "").Trim() : "");
        if (p1.Length > 0) parts.Add(p1);
        if (p2.Length > 0) parts.Add(p2);
        return string.Join(",", parts.ToArray());
    }

    void SetHotkeyValue(int idx, string raw)
    {
        if (idx < 0 || idx >= BindNames.Length) return;
        string s = (raw ?? "").Trim();
        string[] parts = s.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
        hotkeyPrimary[idx].KeyName = parts.Length > 0 ? parts[0].Trim() : "";
        if (hotkeySecondary[idx] != null)
            hotkeySecondary[idx].KeyName = parts.Length > 1 ? parts[1].Trim() : "";
        if (hotkeyClearSecondary[idx] != null)
            hotkeyClearSecondary[idx].Enabled = !busy && hotkeySecondary[idx] != null && hotkeySecondary[idx].KeyName.Length > 0;
    }

    string DefaultBackupPath()
    {
        string docs = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
        return string.IsNullOrWhiteSpace(docs) ? Path.GetFullPath(baseDir) : Path.GetFullPath(docs);
    }

    string EffectiveBackupDir()
    {
        return (backupDir != null && backupDir.Text != null) ? backupDir.Text.Trim() : "";
    }

    string ResolveBackupDir(string raw)
    {
        string s = (raw ?? "").Trim();
        if (s.Length == 0) return DefaultBackupPath();
        try
        {
            return Path.GetFullPath(Path.IsPathRooted(s) ? s : Path.Combine(baseDir, s));
        }
        catch (ArgumentException) { return null; }
        catch (NotSupportedException) { return null; }
        catch (PathTooLongException) { return null; }
    }

    void SaveSettingsClick()
    {
        string resolved = ResolveBackupDir(EffectiveBackupDir());
        if (resolved == null)
        {
            settingsStatus.ForeColor = Pal.Rust;
            settingsStatus.Text = Loc.T("settings.err_invalid_path");
            return;
        }
        string defFull = DefaultBackupPath();
        bool isDefault = defFull != null && resolved.TrimEnd('\\').Equals(defFull.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
        savedBackupDir = isDefault ? DefaultBackupDir : resolved;
        backupDir.Text = resolved;
        SaveSettings();
        settingsStatus.ForeColor = Pal.Phosphor;
        settingsStatus.Text = Loc.T("settings.status_saved");
    }

    string[] ReadHotkeyInputs()
    {
        var arr = new string[BindNames.Length];
        for (int i = 0; i < BindNames.Length; i++) arr[i] = GetHotkeyValue(i);
        return arr;
    }

    string ModDir
    {
        get
        {
            var root = GameRoot();
            return root == null ? null : Path.Combine(root, GameBinary, @"ue4ss\Mods\PacificTogether");
        }
    }
    string ConfigPath { get { return ModDir == null ? null : Path.Combine(ModDir, "config.ini"); } }

    bool NormalizeHotkeys(out string problem)
    {
        problem = null;
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var normalized = new string[BindNames.Length];
        for (int i = 0; i < BindNames.Length; i++)
        {
            string raw = GetHotkeyValue(i);
            if (raw.Length == 0)
            {
                problem = Loc.F("hotkeys.status_empty_key", BindNames[i]);
                return false;
            }
            string[] tokens = raw.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
            if (tokens.Length == 0)
            {
                problem = Loc.F("hotkeys.status_unknown_key", raw);
                return false;
            }
            if (tokens.Length > MaxBinds)
            {
                problem = Loc.F("hotkeys.status_too_many_keys", BindNames[i]);
                return false;
            }
            var canonList = new List<string>();
            foreach (var tok in tokens)
            {
                string t = tok.Trim();
                string canon;
                if (!KnownKeys.TryGetValue(t, out canon))
                {
                    problem = Loc.F("hotkeys.status_unknown_key", t);
                    return false;
                }
                if (!used.Add(canon))
                {
                    problem = Loc.F("hotkeys.status_duplicate_key", canon);
                    return false;
                }
                canonList.Add(canon);
            }
            normalized[i] = string.Join(",", canonList.ToArray());
        }
        for (int i = 0; i < BindNames.Length; i++) SetHotkeyValue(i, normalized[i]);
        return true;
    }

    int CheckHotkeyConflicts()
    {
        int conflicts = 0;
        IntPtr hwnd = IsHandleCreated ? Handle : IntPtr.Zero;
        for (int i = 0; i < BindNames.Length; i++)
        {
            string raw = GetHotkeyValue(i);
            string[] tokens = raw.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries);
            bool anyChecked = false, anyConflict = false;
            foreach (var tok in tokens)
            {
                int vk;
                if (KnownVks.TryGetValue(tok.Trim(), out vk) && hwnd != IntPtr.Zero)
                {
                    anyChecked = true;
                    if (HotkeyCheck.Probe(hwnd, vk) == 1) anyConflict = true;
                }
            }
            if (!anyChecked)
            {
                hotkeyStates[i].ForeColor = Pal.Muted;
                hotkeyStates[i].Text = "—";
            }
            else if (anyConflict)
            {
                conflicts++;
                hotkeyStates[i].ForeColor = Pal.Yellow;
                hotkeyStates[i].Text = Loc.T("hotkeys.in_use");
            }
            else
            {
                hotkeyStates[i].ForeColor = Pal.Phosphor;
                hotkeyStates[i].Text = "OK";
            }
        }
        return conflicts;
    }

    void RefreshHotkeyConflicts(bool updateStatus)
    {
        int c = CheckHotkeyConflicts();
        if (!updateStatus) return;
        if (c > 0)
        {
            hotkeyStatus.ForeColor = Pal.Yellow;
            hotkeyStatus.Text = Loc.F("hotkeys.status_conflicts_found", c);
        }
        else
        {
            hotkeyStatus.ForeColor = Pal.Phosphor;
            hotkeyStatus.Text = Loc.T("hotkeys.status_no_conflicts");
        }
    }

    bool WriteConfig()
    {
        string path = ConfigPath;
        if (path == null || !Directory.Exists(ModDir)) return false;
        try
        {
            var sb = new StringBuilder();
            sb.Append("[General]\r\n");
            sb.Append("language=").Append(Loc.Lang).Append("\r\n\r\n");
            sb.Append("[Keybinds]\r\n");
            for (int i = 0; i < BindNames.Length; i++)
                sb.Append(BindNames[i]).Append('=').Append(savedHotkeys[i]).Append("\r\n");
            File.WriteAllText(path, sb.ToString(), new UTF8Encoding(false));
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    void SaveHotkeysClick()
    {
        string problem;
        if (!NormalizeHotkeys(out problem))
        {
            hotkeyStatus.ForeColor = Pal.Rust;
            hotkeyStatus.Text = problem;
            return;
        }
        savedHotkeys = ReadHotkeyInputs();
        SaveSettings();
        bool wrote = WriteConfig();
        int conflicts = CheckHotkeyConflicts();
        if (conflicts > 0)
        {
            hotkeyStatus.ForeColor = Pal.Yellow;
            hotkeyStatus.Text = Loc.F("hotkeys.status_saved_conflicts", conflicts);
        }
        else if (wrote)
        {
            hotkeyStatus.ForeColor = Pal.Phosphor;
            hotkeyStatus.Text = Loc.T("hotkeys.status_saved_config");
        }
        else
        {
            hotkeyStatus.ForeColor = Pal.Phosphor;
            hotkeyStatus.Text = Loc.T("hotkeys.status_saved_pending");
        }
    }

    static void LoadSavedLanguage()
    {
        if (langForced) return;
        try
        {
            if (File.Exists(Settings))
            {
                var lines = File.ReadAllLines(Settings, Encoding.UTF8);
                foreach (var l in lines)
                {
                    if (l.StartsWith("lang=", StringComparison.OrdinalIgnoreCase))
                    {
                        string norm = Loc.Normalize(l.Substring(5));
                        if (norm != null) { Loc.Lang = norm; return; }
                    }
                }
                if (lines.Length >= 9)
                {
                    string legacy = Loc.Normalize(lines[lines.Length - 1]);
                    if (legacy != null) { Loc.Lang = legacy; return; }
                }
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        Loc.Lang = Loc.SystemDefault();
    }

    void LoadSettings()
    {
        string foundFolder = "";
        string loadedBackup = DefaultBackupDir;
        var loadedKeys = (string[])BindDefaults.Clone();
        try
        {
            if (File.Exists(Settings))
            {
                var lines = File.ReadAllLines(Settings, Encoding.UTF8);
                if (lines.Length > 0 && !string.IsNullOrWhiteSpace(lines[0])) foundFolder = lines[0].Trim();
                for (int i = 1; i < lines.Length; i++)
                {
                    string line = lines[i].Trim();
                    if (line.StartsWith("backup=", StringComparison.OrdinalIgnoreCase))
                    {
                        string v = line.Substring(7).Trim();
                        if (v.Length > 0) loadedBackup = v;
                    }
                    else if (line.StartsWith("key.", StringComparison.OrdinalIgnoreCase))
                    {
                        int eq = line.IndexOf('=');
                        if (eq > 4)
                        {
                            string k = line.Substring(4, eq - 4).Trim();
                            string v = line.Substring(eq + 1).Trim();
                            int idx = Array.IndexOf(BindNames, k);
                            if (idx >= 0 && v.Length > 0) { loadedKeys[idx] = v; }
                        }
                    }
                }
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }

        if (string.IsNullOrWhiteSpace(foundFolder)) foundFolder = DetectGameFolder();
        folder.Text = foundFolder;

        savedBackupDir = loadedBackup;
        backupDir.Text = ResolveBackupDir(savedBackupDir) ?? DefaultBackupPath() ?? DefaultBackupDir;

        savedHotkeys = loadedKeys;
        for (int i = 0; i < BindNames.Length; i++) SetHotkeyValue(i, savedHotkeys[i]);
    }

    void SaveSettings()
    {
        try
        {
            string dir = Path.GetDirectoryName(Settings);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var lines = new List<string>();
            lines.Add((folder.Text ?? "").Trim());
            lines.Add("lang=" + Loc.Lang);
            if (!string.IsNullOrWhiteSpace(savedBackupDir))
                lines.Add("backup=" + savedBackupDir);
            for (int i = 0; i < BindNames.Length; i++)
                lines.Add("key." + BindNames[i] + "=" + savedHotkeys[i]);
            File.WriteAllLines(Settings, lines.ToArray(), new UTF8Encoding(false));
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    static string Stamp(string bin)
    {
        try { return File.ReadAllText(Path.Combine(bin, @"ue4ss\Mods\PacificTogether\version.txt")).Trim(); }
        catch (IOException) { return ""; }
        catch (UnauthorizedAccessException) { return ""; }
    }

    static string BundledVersion()
    {
        var stamp = Stamp(Path.Combine(baseDir, "game"));
        var version = Regex.Match(stamp, @"^PacificTogether-([\d.]+)");
        return version.Success ? "v" + version.Groups[1].Value : "v0.9.8.5";
    }

    string GameRoot()
    {
        try
        {
            var text = folder.Text.Trim();
            if (text.Length == 0) return null;
            var root = Path.GetFullPath(text);
            return File.Exists(Path.Combine(root, GameBinary, "PenDriverPro-Win64-Shipping.exe")) ? root : null;
        }
        catch (ArgumentException) { return null; }
        catch (NotSupportedException) { return null; }
        catch (PathTooLongException) { return null; }
    }

    void RefreshState()
    {
        var root = GameRoot();
        folder.ReadOnly = busy;
        browse.Enabled = !busy;
        install.Enabled = !busy && root != null;
        openDir.Enabled = root != null;
        uninstall.Enabled = false;
        tabInstall.Enabled = !busy;
        tabHotkeys.Enabled = !busy;
        tabSettings.Enabled = !busy;
        langButton.Enabled = !busy;
        saveHotkeys.Enabled = !busy;
        checkHotkeys.Enabled = !busy;
        resetHotkeys.Enabled = !busy;
        backupDir.ReadOnly = busy;
        browseBackup.Enabled = !busy;
        openBackup.Enabled = !busy;
        saveSettingsBtn.Enabled = !busy;
        resetBackup.Enabled = !busy;
        for (int i = 0; i < BindNames.Length; i++)
        {
            hotkeyPrimary[i].Enabled = !busy;
            if (hotkeySecondary[i] != null) hotkeySecondary[i].Enabled = !busy;
            if (hotkeyClearSecondary[i] != null)
                hotkeyClearSecondary[i].Enabled = !busy && hotkeySecondary[i] != null && hotkeySecondary[i].KeyName.Length > 0;
        }

        string tBin = Loc.T("diag.game_binary");
        string tLua = "UE4SS + LUA";
        string tNat = Loc.T("diag.native");
        string tPak = "PACIFICTOGETHER.PAK";

        if (root == null)
        {
            diag.Slots[0] = new DiagStrip.Slot { Title = tBin, Value = Loc.T("diag.not_found"), State = DiagState.Missing };
            diag.Slots[1] = new DiagStrip.Slot { Title = tLua, Value = "—", State = DiagState.Missing };
            diag.Slots[2] = new DiagStrip.Slot { Title = tNat, Value = "—", State = DiagState.Missing };
            diag.Slots[3] = new DiagStrip.Slot { Title = tPak, Value = "—", State = DiagState.Missing };
            diag.Invalidate();
            header.StatusTag = Loc.T("header.status_no_target");
            header.StatusColor = Pal.Yellow;
            header.Invalidate();
            install.Text = Loc.T("install.btn_install");
            state.ForeColor = Pal.Muted;
            state.Text = Loc.T("install.state_no_target");
            consoleStatus.Text = busy ? Loc.T("install.console_running") : Loc.T("install.console_standby");
            consoleStatus.ForeColor = Pal.Yellow;
            return;
        }

        var bin = Path.Combine(root, GameBinary);
        var paks = Path.Combine(root, @"PenDriverPro\Content\Paks\~mods");
        bool lua = Directory.Exists(Path.Combine(bin, @"ue4ss\Mods\PacificTogether\Scripts"));
        bool native = File.Exists(Path.Combine(bin, @"ue4ss\Mods\PacificTogetherNative\dlls\main.dll"));
        bool coopPak = File.Exists(Path.Combine(paks, "PacificTogether.pak"));
        bool legacyPak = File.Exists(Path.Combine(paks, "PT_Multiplayer_P.pak")) || File.Exists(Path.Combine(paks, "PT_Coop_P.pak"));
        bool installed = lua && native && coopPak && !legacyPak;
        bool present = lua || native || coopPak || legacyPak;

        string vOk = Loc.T("diag.installed");
        string vMiss = Loc.T("diag.missing");
        diag.Slots[0] = new DiagStrip.Slot { Title = tBin, Value = Loc.T("diag.verified"), State = DiagState.Ok };
        diag.Slots[1] = new DiagStrip.Slot { Title = tLua, Value = lua ? vOk : vMiss, State = lua ? DiagState.Ok : DiagState.Missing };
        diag.Slots[2] = new DiagStrip.Slot { Title = tNat, Value = native ? vOk : vMiss, State = native ? DiagState.Ok : DiagState.Missing };
        diag.Slots[3] = new DiagStrip.Slot
        {
            Title = tPak,
            Value = !coopPak ? vMiss : (legacyPak ? Loc.T("diag.legacy_pak") : vOk),
            State = !coopPak ? DiagState.Missing : (legacyPak ? DiagState.Warn : DiagState.Ok)
        };
        diag.Invalidate();

        uninstall.Enabled = !busy && present;
        install.Text = installed
            ? Loc.T("install.btn_update")
            : (present ? Loc.T("install.btn_repair") : Loc.T("install.btn_install"));
        install.Invalidate();

        var stamp = Stamp(bin);
        if (busy)
        {
            header.StatusTag = Loc.T("header.status_deploying");
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Yellow;
            state.Text = Loc.T("install.state_deploying");
            consoleStatus.Text = Loc.T("install.console_running");
            consoleStatus.ForeColor = Pal.Yellow;
        }
        else if (installed)
        {
            header.StatusTag = Loc.T("header.status_online");
            header.StatusColor = Pal.Phosphor;
            state.ForeColor = Pal.Phosphor;
            state.Text = Loc.T("install.state_online")
                + (stamp.Length != 0 ? "  //  " + stamp : "");
            consoleStatus.Text = Loc.T("install.console_ready_tag");
            consoleStatus.ForeColor = Pal.Phosphor;
        }
        else if (present)
        {
            header.StatusTag = Loc.T("header.status_partial");
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Yellow;
            state.Text = legacyPak
                ? Loc.T("install.state_legacy_pak")
                : Loc.T("install.state_partial");
            consoleStatus.Text = Loc.T("install.console_attention");
            consoleStatus.ForeColor = Pal.Yellow;
        }
        else
        {
            header.StatusTag = Loc.T("header.status_target_ok");
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Cream;
            state.Text = Loc.T("install.state_ready");
            consoleStatus.Text = Loc.T("install.console_idle");
            consoleStatus.ForeColor = Pal.Muted;
        }
        header.Invalidate();
    }

    static string DetectGameFolder()
    {
        if (!File.Exists(Script)) return "";
        var text = new StringBuilder();
        try { if (Run("-Find", line => text.AppendLine(line)) == 0) return text.ToString().Trim(); }
        catch (Exception) { }
        return "";
    }

    static string QuotePath(string path)
    {
        int slashCount = path.Length - path.TrimEnd('\\').Length;
        return "\"" + path + new string('\\', slashCount) + "\"";
    }

    static int Run(string args, Action<string> line)
    {
        var psi = new ProcessStartInfo("powershell.exe", "-NoProfile -ExecutionPolicy Bypass -File " + QuotePath(Script) + " " + args)
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8, WorkingDirectory = baseDir
        };
        using (var process = Process.Start(psi))
        {
            DataReceivedEventHandler receive = (s, e) => { if (e.Data != null) line(e.Data); };
            process.OutputDataReceived += receive;
            process.ErrorDataReceived += receive;
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    void Log(string text)
    {
        if (output.InvokeRequired) { output.BeginInvoke(new Action<string>(Log), text); return; }
        if (output.ScrollBars == ScrollBars.None && output.Lines.Length >= 6) output.ScrollBars = ScrollBars.Vertical;
        output.AppendText(text + Environment.NewLine);
    }

    static string TranslateScriptLine(string line)
    {
        if (string.IsNullOrEmpty(line) || Loc.Lang == "en") return line;
        const string errPrefix = "ERROR: ";
        if (line.StartsWith(errPrefix, StringComparison.Ordinal))
        {
            string msg = line.Substring(errPrefix.Length).Trim();
            string prefix = Loc.T("script.error_prefix");
            const string pNotDir = "not a Pacific Drive folder: ";
            const string pOutside = "Path is outside the selected game folder: ";
            const string pRedir = "Path is redirected: ";
            const string pIncomplete = "Package incomplete: ";
            if (msg.StartsWith("Pacific Drive not found in your Steam libraries.", StringComparison.Ordinal))
                return prefix + Loc.T("script.err_not_found");
            if (msg.StartsWith(pNotDir, StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.F("script.err_not_game_dir", msg.Substring(pNotDir.Length).Trim());
            if (msg.Equals("close Pacific Drive first", StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.T("script.err_close_game");
            if (msg.StartsWith(pOutside, StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.F("script.err_outside_dir", msg.Substring(pOutside.Length).Trim());
            if (msg.StartsWith(pRedir, StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.F("script.err_redirected", msg.Substring(pRedir.Length).Trim());
            if (msg.StartsWith("your game build differs from the one this mod was tested on", StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.T("script.err_build_mismatch");
            if (msg.StartsWith(pIncomplete, StringComparison.OrdinalIgnoreCase))
                return prefix + Loc.F("script.err_package_incomplete", msg.Substring(pIncomplete.Length).Trim());
            return prefix + msg;
        }
        const string pGame = "Game: ";
        const string pBackup = "Saves backed up to ";
        const string pLegacyStart = "Removed legacy ";
        const string pLegacyEnd = " (now merged into PacificTogether.pak).";
        const string pGuestStart = "Installed as GUEST: the game joins ";
        const string pGuestEnd = " from the main menu.";
        if (line.StartsWith(pGame, StringComparison.Ordinal))
            return Loc.F("script.game", line.Substring(pGame.Length).Trim());
        if (line.StartsWith(pBackup, StringComparison.Ordinal))
            return Loc.F("script.saves_backed_up", line.Substring(pBackup.Length).Trim());
        if (line.StartsWith(pLegacyStart, StringComparison.Ordinal) && line.EndsWith(pLegacyEnd, StringComparison.Ordinal))
            return Loc.F("script.removed_legacy_pak", line.Substring(pLegacyStart.Length, line.Length - pLegacyStart.Length - pLegacyEnd.Length).Trim());
        if (line.Equals("Installed unified PacificTogether.pak into ~mods.", StringComparison.Ordinal))
            return Loc.T("script.installed_pak");
        if (line.StartsWith(pGuestStart, StringComparison.Ordinal) && line.EndsWith(pGuestEnd, StringComparison.Ordinal))
            return Loc.F("script.installed_guest", line.Substring(pGuestStart.Length, line.Length - pGuestStart.Length - pGuestEnd.Length).Trim());
        if (line.Equals("Installed. In Pacific Drive, open Multiplayer to create or join a lobby.", StringComparison.Ordinal))
            return Loc.T("script.installed_done");
        if (line.Equals("Pacific Together removed. Saves and other UE4SS mods were kept.", StringComparison.Ordinal))
            return Loc.T("script.uninstalled_done");
        return line;
    }

    void Execute(bool remove)
    {
        var root = GameRoot();
        if (busy || root == null) return;
        output.Clear();
        if (!File.Exists(Script))
        {
            Log(Loc.T("install.err_missing_script"));
            return;
        }
        string installArgs = "-GameDir " + QuotePath(root);
        if (remove)
        {
            installArgs += " -Uninstall";
        }
        else if (!string.IsNullOrWhiteSpace(savedBackupDir))
        {
            string resolvedBackup = ResolveBackupDir(savedBackupDir);
            if (resolvedBackup != null) installArgs += " -BackupDir " + QuotePath(resolvedBackup);
        }
        SaveSettings();
        busy = true;
        UseWaitCursor = true;
        RefreshState();
        ThreadPool.QueueUserWorkItem(delegate
        {
            int code = 1;
            try { code = Run(installArgs, line => Log(TranslateScriptLine(line))); }
            catch (Exception ex) { Log("[ERR] " + ex.Message); }
            BeginInvoke(new Action(delegate
            {
                busy = false;
                UseWaitCursor = false;
                if (code == 0 && !remove) { WriteConfig(); }
                RefreshState();
                if (code != 0)
                    Log(Loc.F("install.err_stopped", code));
            }));
        });
    }

    [STAThread]
    static void Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (var graphics = Graphics.FromHwnd(IntPtr.Zero)) UI.Px = graphics.DpiX / 96f;

        string shot = null, lang = null;
        int tab = 0;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--shot" && i + 1 < args.Length) shot = args[++i];
            else if (args[i] == "--tab" && i + 1 < args.Length) int.TryParse(args[++i], out tab);
            else if (args[i] == "--lang" && i + 1 < args.Length) lang = args[++i];
        }
        if (lang != null) ForceLanguage(lang);

        while (true)
        {
            var form = new App(tab);
            string shotPath = shot;
            if (shotPath != null)
            {
                form.Shown += delegate
                {
                    Application.DoEvents();
                    using (var bitmap = new Bitmap(form.Width, form.Height))
                    {
                        form.DrawToBitmap(bitmap, new Rectangle(Point.Empty, form.Size));
                        bitmap.Save(shotPath, System.Drawing.Imaging.ImageFormat.Png);
                    }
                    form.Close();
                };
            }
            Application.Run(form);
            if (!form.Restart) break;
            tab = form.RestartTab;
            shot = null;
        }
    }
}
