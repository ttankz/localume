// The tray icon and the panel that opens from it.
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using Microsoft.Win32;

namespace Localume;

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--render", var path])   // screenshot with made-up data
        {
            using var panel = new Panel();
            var hour = DateTimeOffset.Now.ToUnixTimeSeconds() / 3600 * 3600;
            panel.Set(new Status("Ollama", "gpt-oss:20b", 12.7e9, "Writing", 67),
                Enumerable.Range(0, 8).Select(i => new Record { Time = hour - i * 3600, Model = "gpt-oss:20b", Input = 9000, Output = 1500 + i % 3 * 2200 }).ToList());
            panel.CreateControl();
            using var picture = new Bitmap(panel.Width, panel.Height);
            panel.DrawToBitmap(picture, new Rectangle(0, 0, panel.Width, panel.Height));
            picture.Save(path, ImageFormat.Png);
            return;
        }
        using var only = new Mutex(true, "Localume", out var first);
        if (first) Application.Run(new Tray());
    }
}

class Tray : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    readonly Engines engines = new();
    readonly Panel panel = new();
    readonly NotifyIcon icon = new() { Visible = true, Text = "Localume" };
    readonly System.Windows.Forms.Timer timer = new() { Interval = 500 };
    readonly Dictionary<Color, Icon> icons = [];

    public Tray()
    {
        var login = new ToolStripMenuItem("Open at login") { Checked = Registry.CurrentUser.OpenSubKey(RunKey)?.GetValue("Localume") is not null };
        login.Click += (_, _) =>
        {
            using var key = Registry.CurrentUser.CreateSubKey(RunKey);
            if (login.Checked) key.DeleteValue("Localume", false);
            else key.SetValue("Localume", $"\"{Environment.ProcessPath}\"");
            login.Checked = !login.Checked;
        };
        var menu = new ContextMenuStrip();
        menu.Items.Add("Open", null, (_, _) => Open());
        menu.Items.Add(login);
        menu.Items.Add("Get updates", null, (_, _) => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("https://github.com/ttankz/localume/releases") { UseShellExecute = true }));
        menu.Items.Add("Quit", null, (_, _) => { icon.Visible = false; ExitThread(); });
        icon.ContextMenuStrip = menu;
        icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) Open(); };
        icon.Icon = Dot(Color.Gray);
        timer.Tick += async (_, _) => await Tick();
        timer.Start();
    }

    async Task Tick()
    {
        timer.Stop();   // never two looks at once
        try
        {
            var found = await engines.Look();
            var now = found.FirstOrDefault(s => s.Busy) ?? found.FirstOrDefault();
            panel.Set(now, engines.History);
            icon.Icon = Dot(now is null ? Color.Gray : now.Busy ? Color.LimeGreen : Color.DodgerBlue);
            var text = now is null ? "Localume: no model loaded" : $"{Core.ModelName(now.Model)} · {now.State}";
            icon.Text = text.Length > 63 ? text[..63] : text;
            timer.Interval = now is { Busy: true } ? 1000 : 3000;
        }
        finally { timer.Start(); }
    }

    void Open()
    {
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        panel.Location = new Point(area.Right - panel.Width - 8, area.Bottom - panel.Height - 8);
        panel.Show();
        panel.Activate();
    }

    /// One icon per colour, drawn once: making a new one each tick leaks handles.
    Icon Dot(Color colour)
    {
        if (icons.TryGetValue(colour, out var made)) return made;
        using var picture = new Bitmap(32, 32);
        using var g = Graphics.FromImage(picture);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var brush = new SolidBrush(colour);
        g.FillEllipse(brush, 4, 4, 24, 24);
        return icons[colour] = Icon.FromHandle(picture.GetHicon());
    }
}

class Panel : Form
{
    Status? now;
    List<Record> history = [];

    public Panel()
    {
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        TopMost = true;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.None;
        Size = new Size((int)(340 * DeviceDpi / 96f), (int)(380 * DeviceDpi / 96f));
        BackColor = Color.FromArgb(32, 32, 34);
        Deactivate += (_, _) => Hide();
    }

    public void Set(Status? status, List<Record> records) { now = status; history = records; Invalidate(); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        g.Clear(BackColor);
        g.ScaleTransform(DeviceDpi / 96f, DeviceDpi / 96f);
        using var big = new Font("Segoe UI Semibold", 20, GraphicsUnit.Pixel);
        using var normal = new Font("Segoe UI", 13, GraphicsUnit.Pixel);
        using var grey = new SolidBrush(Color.FromArgb(160, 160, 165));
        using var card = new SolidBrush(Color.FromArgb(46, 46, 49));
        using var blue = new SolidBrush(Color.DodgerBlue);
        void Text(string s, Font f, Brush b, float x, float y) => g.DrawString(s, f, b, x, y);

        Text(now is null ? "Local AI" : Core.ModelName(now.Model), big, Brushes.White, 14, 12);
        Text(now is null ? "No model loaded" : $"{now.State} · {now.Engine}", normal, grey, 16, 40);

        g.FillRectangle(card, 14, 68, 152, 58);
        g.FillRectangle(card, 174, 68, 152, 58);
        Text("Speed", normal, grey, 22, 74);
        Text(now is { Speed: > 0 } ? $"{now.Speed:0} tokens/s" : "–", big, Brushes.White, 20, 94);
        Text("Memory", normal, grey, 182, 74);
        Text(now is { Memory: > 0 } ? $"{now.Memory / 1073741824:0.0} GB" : "–", big, Brushes.White, 180, 94);

        var today = DateTime.Today;
        double Since(DateTime day) => history.Where(r => DateTimeOffset.FromUnixTimeSeconds(r.Time).LocalDateTime >= day).Sum(r => r.Input + r.Output);
        var columns = new (string Label, double Value)[] { ("Today", Since(today)), ("7 days", Since(today.AddDays(-6))), ("All", history.Sum(r => r.Input + r.Output)) };
        Text("Tokens used", normal, grey, 14, 140);
        for (var i = 0; i < 3; i++)
        {
            Text(Core.Short(columns[i].Value), big, Brushes.White, 14 + i * 106, 160);
            Text(columns[i].Label, normal, grey, 16 + i * 106, 186);
        }

        // Today, hour by hour
        var hours = new double[24];
        foreach (var r in history)
        {
            var when = DateTimeOffset.FromUnixTimeSeconds(r.Time).LocalDateTime;
            if (when.Date == today) hours[when.Hour] += r.Input + r.Output;
        }
        var top = Math.Max(1, hours.Max());
        g.FillRectangle(card, 14, 214, 312, 126);
        for (var h = 0; h < 24; h++)
        {
            var height = hours[h] > 0 ? Math.Max(2, (float)(100 * hours[h] / top)) : 0;
            g.FillRectangle(blue, 22 + h * 12.4f, 330 - height, 9, height);
        }
        Text("Counted while Localume is open", normal, grey, 14, 352);
    }
}
