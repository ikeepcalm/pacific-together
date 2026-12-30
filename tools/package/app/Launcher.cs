// Pacific Together installer — ARDA / Olympic Exclusion Zone terminal UI.
// C# 5 (.NET Framework csc.exe built into Windows), WinForms + GDI+, zero external dependencies.
// Install logic stays in install.ps1; this app drives it and shows live component diagnostics.
// No embedded payload (keeps AV clean). Test flag: --shot <png> renders the window to a PNG and exits.
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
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
[assembly: System.Reflection.AssemblyVersion("0.9.8.4")]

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
    public static Font Head(float pt, bool bold) { return Make("Bahnschrift SemiBold", "Segoe UI Semibold", pt, bold ? FontStyle.Bold : FontStyle.Regular); }
    public static Font Body(float pt) { return Make("Segoe UI", "Arial", pt, FontStyle.Regular); }
    public static Font Mono(float pt, bool bold) { return Make("Consolas", "Courier New", pt, bold ? FontStyle.Bold : FontStyle.Regular); }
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

enum Kind { Normal, Primary, Danger }

class PtButton : Control, IButtonControl
{
    public Kind K = Kind.Normal;
    bool hover, down;
    DialogResult dialogResult;

    public DialogResult DialogResult { get { return dialogResult; } set { dialogResult = value; } }
    public void NotifyDefault(bool value) { Invalidate(); }
    public void PerformClick() { if (Enabled) OnClick(EventArgs.Empty); }

    public PtButton(string text, Kind k)
    {
        K = k; Text = text;
        Font = UI.Mono(9.5f, true);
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

        if (K == Kind.Primary)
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
        using (var p = new Pen(border, Math.Max(1, UI.S(1)))) g.DrawRectangle(p, r);

        if (Enabled && K == Kind.Primary)
        {
            var inner = new Rectangle(UI.S(3), UI.S(3), Width - 1 - UI.S(6), Height - 1 - UI.S(6));
            UI.DrawCornerTicks(g, inner, Pal.InkDark, UI.S(5));
        }
        else if (Enabled && hover)
        {
            UI.DrawCornerTicks(g, r, K == Kind.Danger ? Pal.Rust : Pal.Yellow, UI.S(6));
        }

        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine
            | (ShowKeyboardCues ? 0 : TextFormatFlags.HidePrefix);
        TextRenderer.DrawText(g, Text, Font, new Rectangle(0, 0, Width, Height), fg, flags);

        if (Focused && ShowFocusCues)
        {
            using (var p = new Pen(Pal.Phosphor, Math.Max(2, UI.S(2))))
                g.DrawRectangle(p, UI.S(2), UI.S(2), Width - 1 - UI.S(4), Height - 1 - UI.S(4));
        }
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
        using (var fTitle = UI.Head(23f, true))
        {
            var slashSz = TextRenderer.MeasureText(g, "/", fTitle, Size.Empty, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "/", fTitle, new Point(padX, UI.S(12)), Pal.Yellow, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "PACIFIC TOGETHER", fTitle, new Point(padX + slashSz.Width + UI.S(2), UI.S(12)), Pal.Cream, TextFormatFlags.NoPadding);
        }

        using (var fSub = UI.Mono(8.5f, false))
        {
            TextRenderer.DrawText(g, "ARDA CO-OP DEPLOYMENT TERMINAL  //  OLYMPIC EXCLUSION ZONE",
                fSub, new Point(padX + UI.S(2), UI.S(56)), Pal.Muted, TextFormatFlags.NoPadding);
        }

        // Right-side ARC telemetry badge
        string verText = string.IsNullOrEmpty(Version) ? "CO-OP BUILD" : "BUILD " + Version.ToUpperInvariant();
        string subText = "PROTO 14  //  " + StatusTag;
        using (var fBadge = UI.Mono(9.5f, true))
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
        Slots[3] = new Slot { Title = "PT_COOP_P.PAK", Value = "NOT INSTALLED", State = DiagState.Missing };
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
                // Top 2px status bar on each diagnostic module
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
    static readonly string BaseDir = AppDomain.CurrentDomain.BaseDirectory;
    static readonly string Script = Path.Combine(BaseDir, "install.ps1");
    static readonly string Settings = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        @"PacificTogether\launcher.txt");
    const string GameBinary = @"PenDriverPro\Binaries\Win64";

    readonly ArdaHeader header;
    readonly DiagStrip diag;
    readonly FramedBox folderFrame;
    readonly TextBox folder, output;
    readonly Label state, consoleStatus;
    readonly PtButton browse, install, uninstall, openDir;
    bool busy;

    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);

    public App()
    {
        Text = "Pacific Together // ARDA Mod Installer";
        BackColor = Pal.Bg;
        ForeColor = Pal.Cream;
        Font = UI.Body(10f);
        AutoScaleMode = AutoScaleMode.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(UI.S(740), UI.S(480));
        MinimumSize = new Size(UI.S(600), UI.S(440));

        header = new ArdaHeader { Dock = DockStyle.Top, Height = UI.S(92), Version = BundledVersion() };

        var body = new TableLayoutPanel
        {
            ColumnCount = 1, RowCount = 6, Dock = DockStyle.Fill, BackColor = Pal.Bg,
            Padding = new Padding(UI.S(22), UI.S(16), UI.S(22), UI.S(18))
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
            Text = "/TARGET DIRECTORY  —  &Pacific Drive",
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
            ForeColor = Pal.Cream, Font = UI.Mono(10f, false),
            AccessibleName = "Pacific Drive folder"
        };
        folderFrame.Controls.Add(folder);

        browse = new PtButton("&BROWSE...", Kind.Normal) { Dock = DockStyle.Fill, Margin = new Padding(0, UI.S(2), 0, UI.S(2)) };
        browse.Click += delegate
        {
            using (var dialog = new FolderBrowserDialog
            {
                Description = "Select the Pacific Drive folder (containing PenDriverPro)",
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
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(188)));
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, UI.S(138)));
        actionRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        actionRow.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        install = new PtButton("&INSTALL MOD", Kind.Primary) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(10), 0) };
        uninstall = new PtButton("&UNINSTALL", Kind.Danger) { Dock = DockStyle.Fill, Margin = new Padding(0, 0, UI.S(10), 0) };

        var rightWrap = new Panel { Dock = DockStyle.Fill, Margin = new Padding(0) };
        openDir = new PtButton("&OPEN FOLDER", Kind.Normal) { Dock = DockStyle.Right, Width = UI.S(136) };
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

        // Recessed CRT terminal console panel
        var consoleBox = new FramedBox { Dock = DockStyle.Fill, BorderColor = Pal.Rule, Padding = new Padding(1) };
        var consoleHeader = new Panel { Dock = DockStyle.Top, Height = UI.S(26), BackColor = Pal.Chassis, Padding = new Padding(UI.S(10), UI.S(5), UI.S(10), 0) };
        var consoleTitle = new Label
        {
            Text = "// DEPLOYMENT CONSOLE", Dock = DockStyle.Left, AutoSize = true,
            ForeColor = Pal.Muted, Font = UI.Mono(8f, true)
        };
        consoleStatus = new Label
        {
            Text = "IDLE", Dock = DockStyle.Right, AutoSize = true,
            ForeColor = Pal.Yellow, Font = UI.Mono(8f, true)
        };
        consoleHeader.Controls.Add(consoleTitle);
        consoleHeader.Controls.Add(consoleStatus);

        var outputWrap = new Panel { Dock = DockStyle.Fill, BackColor = Pal.Recess, Padding = new Padding(UI.S(10), UI.S(8), UI.S(6), UI.S(6)) };
        output = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.None,
            BackColor = Pal.Recess, ForeColor = Pal.ConsoleText, BorderStyle = BorderStyle.None,
            Font = UI.Mono(9f, false), Margin = new Padding(0), AccessibleName = "Installer output",
            Text = "ARDA CO-OP DEPLOYMENT TERMINAL READY." + Environment.NewLine
                 + "Single-pak distribution (PacificTogether.pak + UE4SS + Native C++ DLL)." + Environment.NewLine
                 + "Saves, player_id.txt, nickname.txt, and other mods are preserved automatically."
        };
        outputWrap.Controls.Add(output);
        consoleBox.Controls.Add(outputWrap);
        consoleBox.Controls.Add(consoleHeader);
        body.Controls.Add(consoleBox, 0, 5);

        Controls.Add(body);
        Controls.Add(header);

        folder.Text = LoadFolder();
        folder.TextChanged += delegate { RefreshState(); };
        folder.GotFocus += delegate { folderFrame.BorderColor = Pal.Yellow; folderFrame.Invalidate(); };
        folder.LostFocus += delegate { folderFrame.BorderColor = Pal.RuleBright; folderFrame.Invalidate(); };

        install.Click += delegate { Execute(false); };
        uninstall.Click += delegate
        {
            if (MessageBox.Show(this, "Remove Pacific Together from this folder? Saves and other mods will be kept.",
                Text, MessageBoxButtons.OKCancel, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.OK)
                Execute(true);
        };
        FormClosing += delegate (object sender, FormClosingEventArgs e) { if (busy) e.Cancel = true; };
        Load += delegate { int v = 1; try { DwmSetWindowAttribute(Handle, 20, ref v, 4); } catch { } };
        RefreshState();
    }

    static string Stamp(string bin)
    {
        try { return File.ReadAllText(Path.Combine(bin, @"ue4ss\Mods\PacificTogether\version.txt")).Trim(); }
        catch (IOException) { return ""; }
        catch (UnauthorizedAccessException) { return ""; }
    }

    static string BundledVersion()
    {
        var stamp = Stamp(Path.Combine(BaseDir, "game"));
        var version = Regex.Match(stamp, @"^PacificTogether-([\d.]+)");
        return version.Success ? "v" + version.Groups[1].Value : "v0.9.8.4";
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

        if (root == null)
        {
            diag.Slots[0] = new DiagStrip.Slot { Title = "GAME BINARY", Value = "NOT FOUND", State = DiagState.Missing };
            diag.Slots[1] = new DiagStrip.Slot { Title = "UE4SS + LUA", Value = "—", State = DiagState.Missing };
            diag.Slots[2] = new DiagStrip.Slot { Title = "NATIVE C++", Value = "—", State = DiagState.Missing };
            diag.Slots[3] = new DiagStrip.Slot { Title = "PT_COOP_P.PAK", Value = "—", State = DiagState.Missing };
            diag.Invalidate();
            header.StatusTag = "NO TARGET";
            header.StatusColor = Pal.Yellow;
            header.Invalidate();
            install.Text = "&INSTALL MOD";
            state.ForeColor = Pal.Muted;
            state.Text = "> Select the Pacific Drive game folder containing PenDriverPro.";
            consoleStatus.Text = busy ? "RUNNING" : "STANDBY";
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

        diag.Slots[0] = new DiagStrip.Slot { Title = "GAME BINARY", Value = "VERIFIED", State = DiagState.Ok };
        diag.Slots[1] = new DiagStrip.Slot { Title = "UE4SS + LUA", Value = lua ? "INSTALLED" : "MISSING", State = lua ? DiagState.Ok : DiagState.Missing };
        diag.Slots[2] = new DiagStrip.Slot { Title = "NATIVE C++", Value = native ? "INSTALLED" : "MISSING", State = native ? DiagState.Ok : DiagState.Missing };
        diag.Slots[3] = new DiagStrip.Slot
        {
            Title = "PT_COOP_P.PAK",
            Value = !coopPak ? "MISSING" : (legacyPak ? "LEGACY PAK" : "INSTALLED"),
            State = !coopPak ? DiagState.Missing : (legacyPak ? DiagState.Warn : DiagState.Ok)
        };
        diag.Invalidate();

        uninstall.Enabled = !busy && present;
        install.Text = installed ? "&UPDATE / REPAIR" : (present ? "&REPAIR INSTALL" : "&INSTALL MOD");
        install.Invalidate();

        var stamp = Stamp(bin);
        if (busy)
        {
            header.StatusTag = "DEPLOYING";
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Yellow;
            state.Text = "> Applying changes to Pacific Drive directory...";
            consoleStatus.Text = "RUNNING";
            consoleStatus.ForeColor = Pal.Yellow;
        }
        else if (installed)
        {
            header.StatusTag = "ONLINE";
            header.StatusColor = Pal.Phosphor;
            state.ForeColor = Pal.Phosphor;
            state.Text = "> Mod installed and ready" + (stamp.Length != 0 ? "  //  " + stamp : "");
            consoleStatus.Text = "READY";
            consoleStatus.ForeColor = Pal.Phosphor;
        }
        else if (present)
        {
            header.StatusTag = "PARTIAL";
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Yellow;
            state.Text = legacyPak
                ? "> Old mod .pak detected. Click REPAIR INSTALL to upgrade cleanly."
                : "> Partial installation detected. Click REPAIR INSTALL to restore missing files.";
            consoleStatus.Text = "ATTENTION";
            consoleStatus.ForeColor = Pal.Yellow;
        }
        else
        {
            header.StatusTag = "TARGET OK";
            header.StatusColor = Pal.Yellow;
            state.ForeColor = Pal.Cream;
            state.Text = "> Pacific Drive detected. Ready to deploy Pacific Together.";
            consoleStatus.Text = "IDLE";
            consoleStatus.ForeColor = Pal.Muted;
        }
        header.Invalidate();
    }

    static string LoadFolder()
    {
        try
        {
            var previous = File.ReadLines(Settings).FirstOrDefault();
            if (!string.IsNullOrWhiteSpace(previous)) return previous;
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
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
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8, WorkingDirectory = BaseDir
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

    void Execute(bool remove)
    {
        var root = GameRoot();
        if (busy || root == null) return;
        output.Clear();
        if (!File.Exists(Script))
        {
            Log("[ERR] Extract the entire archive and run PacificTogether.exe from the extracted folder.");
            return;
        }
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Settings));
            File.WriteAllText(Settings, root);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        busy = true;
        UseWaitCursor = true;
        RefreshState();
        ThreadPool.QueueUserWorkItem(delegate
        {
            int code = 1;
            try { code = Run("-GameDir " + QuotePath(root) + (remove ? " -Uninstall" : ""), Log); }
            catch (Exception ex) { Log("[ERR] " + ex.Message); }
            BeginInvoke(new Action(delegate
            {
                busy = false;
                UseWaitCursor = false;
                RefreshState();
                if (code != 0) Log("[ERR] The operation stopped (exit " + code + "). See details above.");
            }));
        });
    }

    [STAThread]
    static void Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (var graphics = Graphics.FromHwnd(IntPtr.Zero)) UI.Px = graphics.DpiX / 96f;
        var form = new App();
        if (args.Length == 2 && args[0] == "--shot")
            form.Shown += delegate
            {
                Application.DoEvents();
                using (var bitmap = new Bitmap(form.Width, form.Height))
                {
                    form.DrawToBitmap(bitmap, new Rectangle(Point.Empty, form.Size));
                    bitmap.Save(args[1], System.Drawing.Imaging.ImageFormat.Png);
                }
                form.Close();
            };
        Application.Run(form);
    }
}
