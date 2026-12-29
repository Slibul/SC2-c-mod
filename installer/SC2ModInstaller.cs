using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("SC2 Custom Marathon Mod v2.1.0 Installer")]
[assembly: AssemblyDescription("One-click installer for Shadow Corridor 2 Custom Marathon & Multiplayer Expansion Mod v2.1.0")]
[assembly: AssemblyProduct("SC2 Custom Marathon Mod")]
[assembly: AssemblyVersion("2.1.0.0")]
[assembly: AssemblyFileVersion("2.1.0.0")]

namespace SC2ModInstaller
{
    internal static class Program
    {
        public const string ModVersion = "2.1.0";
        public const string PayloadResourceName = "SC2ModPayload.zip";
        public const string Ue4ssZipUrl = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip";
        public const string RepoUrl = "https://github.com/Slibul/SC2-c-mod";

        [STAThread]
        static int Main(string[] args)
        {
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072 | (SecurityProtocolType)768 | SecurityProtocolType.Tls;

            // Optional CLI mode for automated testing & scripted installs:
            //   --install --path="<GameRoot>" [--no-ue4ss]
            //   --uninstall --path="<GameRoot>" [--delete-data]
            string cliMode = null;
            string cliPath = null;
            bool cliNoUe4ss = false;
            bool cliDeleteData = false;
            foreach (string a in args)
            {
                if (a.Equals("--install", StringComparison.OrdinalIgnoreCase) || a.Equals("/install", StringComparison.OrdinalIgnoreCase))
                    cliMode = "install";
                else if (a.Equals("--uninstall", StringComparison.OrdinalIgnoreCase) || a.Equals("/uninstall", StringComparison.OrdinalIgnoreCase))
                    cliMode = "uninstall";
                else if (a.Equals("--no-ue4ss", StringComparison.OrdinalIgnoreCase))
                    cliNoUe4ss = true;
                else if (a.Equals("--delete-data", StringComparison.OrdinalIgnoreCase))
                    cliDeleteData = true;
                else if (a.StartsWith("--path=", StringComparison.OrdinalIgnoreCase))
                    cliPath = a.Substring(7).Trim('"');
                else if (a.StartsWith("/path=", StringComparison.OrdinalIgnoreCase))
                    cliPath = a.Substring(6).Trim('"');
            }

            if (cliMode != null)
            {
                try
                {
                    string root = string.IsNullOrWhiteSpace(cliPath) ? InstallerEngine.AutoDetectGameRoot() : InstallerEngine.NormalizeGameRoot(cliPath);
                    if (string.IsNullOrWhiteSpace(root))
                    {
                        Console.Error.WriteLine("ERROR: ShadowCorridor2 path not found.");
                        return 2;
                    }
                    if (cliMode == "install")
                    {
                        InstallerEngine.Install(root, !cliNoUe4ss, msg => Console.WriteLine(msg), null);
                    }
                    else
                    {
                        InstallerEngine.Uninstall(root, !cliDeleteData, msg => Console.WriteLine(msg));
                    }
                    return 0;
                }
                catch (Exception ex)
                {
                    Console.Error.WriteLine("ERROR: " + ex.Message);
                    return 1;
                }
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
            return 0;
        }
    }

    internal static class Loc
    {
        public static string Lang = DetectLang();

        private static string DetectLang()
        {
            string ui = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.ToLowerInvariant();
            if (ui == "ko") return "ko";
            if (ui == "ja") return "ja";
            return "en";
        }

        public static string T(string ko, string en, string ja)
        {
            if (Lang == "ko") return ko;
            if (Lang == "ja") return ja;
            return en;
        }
    }

    internal sealed class InstallStatus
    {
        public bool ValidGameDir;
        public string Win64Dir;
        public string Ue4ssLayout; // "flat", "nested", "none"
        public string ActiveModsDir;
        public bool ModInstalled;
        public bool NativeInstalled;
        public bool GameRunning;
    }

    internal static class InstallerEngine
    {
        public static string NormalizeGameRoot(string input)
        {
            if (string.IsNullOrWhiteSpace(input)) return "";
            string p = input.Trim().Trim('"').TrimEnd('\\', '/');
            // Allow user to select Win64, Binaries, or inner ShadowCorridor2 folder
            for (int i = 0; i < 4; i++)
            {
                if (Directory.Exists(Path.Combine(p, @"ShadowCorridor2\Binaries\Win64")))
                    return p;
                if (File.Exists(Path.Combine(p, "ShadowCorridor2-Win64-Shipping.exe")))
                {
                    DirectoryInfo d = Directory.GetParent(p); // Binaries
                    if (d != null && d.Parent != null && d.Parent.Parent != null)
                        return d.Parent.Parent.FullName;
                }
                DirectoryInfo parent = Directory.GetParent(p);
                if (parent == null) break;
                p = parent.FullName;
            }
            return input.Trim().Trim('"');
        }

        public static string AutoDetectGameRoot()
        {
            var candidates = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            Action<string> addCand = path =>
            {
                if (!string.IsNullOrWhiteSpace(path) && seen.Add(path))
                    candidates.Add(path);
            };

            // 1. Steam Registry + libraryfolders.vdf
            var steamRoots = new List<string>();
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Valve\Steam"))
                {
                    string s = (k != null) ? (k.GetValue("SteamPath") as string) : null;
                    if (!string.IsNullOrWhiteSpace(s)) steamRoots.Add(s.Replace('/', '\\'));
                }
            }
            catch { }
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\WOW6432Node\Valve\Steam"))
                {
                    string s = (k != null) ? (k.GetValue("InstallPath") as string) : null;
                    if (!string.IsNullOrWhiteSpace(s)) steamRoots.Add(s);
                }
            }
            catch { }
            steamRoots.Add(@"C:\Program Files (x86)\Steam");
            steamRoots.Add(@"C:\Program Files\Steam");

            foreach (string sr in steamRoots)
            {
                addCand(Path.Combine(sr, @"steamapps\common\ShadowCorridor2"));
                string vdf = Path.Combine(sr, @"steamapps\libraryfolders.vdf");
                if (File.Exists(vdf))
                {
                    try
                    {
                        foreach (string line in File.ReadAllLines(vdf))
                        {
                            Match m = Regex.Match(line, "\"path\"\\s+\"([^\"]+)\"");
                            if (m.Success)
                            {
                                string lib = m.Groups[1].Value.Replace(@"\\", @"\");
                                addCand(Path.Combine(lib, @"steamapps\common\ShadowCorridor2"));
                            }
                        }
                    }
                    catch { }
                }
            }

            // 2. Common library drives
            foreach (string drv in new[] { "D", "C", "E", "F", "G" })
            {
                addCand(drv + @":\SteamLibrary\steamapps\common\ShadowCorridor2");
                addCand(drv + @":\Steam\steamapps\common\ShadowCorridor2");
            }

            foreach (string c in candidates)
            {
                if (Directory.Exists(Path.Combine(c, @"ShadowCorridor2\Binaries\Win64")))
                    return c;
            }
            return "";
        }

        public static InstallStatus Inspect(string gameRoot)
        {
            var st = new InstallStatus();
            st.GameRunning = IsGameRunning();
            if (string.IsNullOrWhiteSpace(gameRoot)) return st;

            string root = NormalizeGameRoot(gameRoot);
            string win64 = Path.Combine(root, @"ShadowCorridor2\Binaries\Win64");
            st.Win64Dir = win64;
            st.ValidGameDir = Directory.Exists(win64);
            if (!st.ValidGameDir) return st;

            string flatDll = Path.Combine(win64, "UE4SS.dll");
            string nestedDll = Path.Combine(win64, @"ue4ss\UE4SS.dll");
            string flatMods = Path.Combine(win64, "Mods");
            string nestedMods = Path.Combine(win64, @"ue4ss\Mods");

            if (File.Exists(flatDll))
            {
                st.Ue4ssLayout = "flat";
                st.ActiveModsDir = flatMods;
            }
            else if (File.Exists(nestedDll))
            {
                st.Ue4ssLayout = "nested";
                st.ActiveModsDir = nestedMods;
            }
            else if (Directory.Exists(flatMods))
            {
                st.Ue4ssLayout = "flat";
                st.ActiveModsDir = flatMods;
            }
            else if (Directory.Exists(nestedMods))
            {
                st.Ue4ssLayout = "nested";
                st.ActiveModsDir = nestedMods;
            }
            else
            {
                st.Ue4ssLayout = "none";
                st.ActiveModsDir = nestedMods;
            }

            st.ModInstalled = Directory.Exists(Path.Combine(st.ActiveModsDir, "SC2_CustomMarathonMod"));
            st.NativeInstalled = File.Exists(Path.Combine(st.ActiveModsDir, @"SC2_LobbyNative\dlls\main.dll"));
            return st;
        }

        public static bool IsGameRunning()
        {
            try
            {
                return Process.GetProcessesByName("ShadowCorridor2-Win64-Shipping").Length > 0;
            }
            catch { return false; }
        }

        public static void Install(string rawGameRoot, bool autoInstallUe4ss, Action<string> log, Action<int> progress)
        {
            Action<int> setProg = p => { if (progress != null) progress(Math.Max(0, Math.Min(100, p))); };
            string root = NormalizeGameRoot(rawGameRoot);
            InstallStatus st = Inspect(root);
            if (!st.ValidGameDir)
                throw new InvalidOperationException("ShadowCorridor2\\Binaries\\Win64 not found: " + root);

            setProg(5);
            log("[INFO] Game folder: " + root);

            // 1. Auto-install official UE4SS v4.0.0 if missing
            if (st.Ue4ssLayout == "none")
            {
                if (!autoInstallUe4ss)
                    throw new InvalidOperationException("UE4SS v4.0.0 is not installed in " + st.Win64Dir);

                log("[1/4] Downloading official UE4SS v4.0.0 from GitHub...");
                string tmpZip = Path.Combine(Path.GetTempPath(), "UE4SS_v4.0.0_" + Guid.NewGuid().ToString("N") + ".zip");
                try
                {
                    using (var wc = new WebClient())
                    {
                        wc.Headers.Add("User-Agent", "SC2ModInstaller/2.0.0");
                        wc.DownloadProgressChanged += (s, e) => setProg(10 + (int)(e.ProgressPercentage * 0.45));
                        Task dl = wc.DownloadFileTaskAsync(new Uri(Program.Ue4ssZipUrl), tmpZip);
                        dl.GetAwaiter().GetResult();
                    }
                    setProg(58);
                    log("[1/4] Extracting UE4SS v4.0.0 -> " + st.Win64Dir);
                    ExtractZipPreserveSettings(tmpZip, st.Win64Dir);
                    log("[OK] UE4SS v4.0.0 installed.");
                }
                finally
                {
                    TryDeleteFile(tmpZip);
                }
                st = Inspect(root);
            }
            else
            {
                log("[1/4] Detected existing UE4SS (" + st.Ue4ssLayout + "): " + st.ActiveModsDir);
            }
            setProg(65);

            // 2. Remove legacy incompatible UE5.4 pak & inactive duplicate mod folders
            foreach (string relPak in new[] {
                @"ShadowCorridor2\Content\Paks\SC2_CustomMarathon_P.pak",
                @"ShadowCorridor2\Content\Paks\~mods\SC2_CustomMarathon_P.pak"
            })
            {
                string lp = Path.Combine(root, relPak);
                if (File.Exists(lp))
                {
                    TryDeleteFile(lp);
                    log("[OK] Removed legacy Pak: " + lp);
                }
            }

            string inactiveMods = (st.Ue4ssLayout == "flat")
                ? Path.Combine(st.Win64Dir, @"ue4ss\Mods")
                : Path.Combine(st.Win64Dir, "Mods");
            if (Directory.Exists(inactiveMods))
            {
                foreach (string dup in new[] { "SC2_CustomMarathonMod", "SC2_LobbyNative" })
                {
                    string dp = Path.Combine(inactiveMods, dup);
                    if (Directory.Exists(dp))
                    {
                        TryDeleteDir(dp);
                        log("[OK] Removed inactive duplicate: " + dp);
                    }
                }
                CleanModsTxt(Path.Combine(inactiveMods, "mods.txt"));
            }

            Directory.CreateDirectory(st.ActiveModsDir);
            string luaDest = Path.Combine(st.ActiveModsDir, "SC2_CustomMarathonMod");
            string nativeDest = Path.Combine(st.ActiveModsDir, "SC2_LobbyNative");

            // 3. Preserve Data\ (config.json, suspend.json, records.json)
            string dataBackup = null;
            string existingData = Path.Combine(luaDest, "Data");
            if (Directory.Exists(existingData))
            {
                dataBackup = Path.Combine(Path.GetTempPath(), "SC2_CM_Data_" + Guid.NewGuid().ToString("N"));
                CopyDirectory(existingData, dataBackup);
                log("[2/4] Backed up existing Data\\ settings & records.");
            }
            setProg(74);

            // 4. Extract embedded mod payload zip
            log("[3/4] Installing SC2_CustomMarathonMod v" + Program.ModVersion + " + SC2_LobbyNative...");
            string stagingDir = Path.Combine(Path.GetTempPath(), "SC2_CM_Stage_" + Guid.NewGuid().ToString("N"));
            try
            {
                Assembly asm = Assembly.GetExecutingAssembly();
                using (Stream res = asm.GetManifestResourceStream(Program.PayloadResourceName))
                {
                    if (res == null)
                        throw new InvalidOperationException("Embedded payload missing: " + Program.PayloadResourceName);
                    using (var archive = new ZipArchive(res, ZipArchiveMode.Read))
                    {
                        ExtractZipArchive(archive, stagingDir);
                    }
                }

                string stagedLua = Path.Combine(stagingDir, "SC2_CustomMarathonMod");
                string stagedNative = Path.Combine(stagingDir, "SC2_LobbyNative");

                if (Directory.Exists(luaDest))
                    TryDeleteDir(luaDest);
                CopyDirectory(stagedLua, luaDest);

                if (dataBackup != null && Directory.Exists(dataBackup))
                {
                    CopyDirectory(dataBackup, Path.Combine(luaDest, "Data"));
                    TryDeleteDir(dataBackup);
                    log("[OK] Restored existing Data\\ config/records.");
                }
                log("[OK] Installed Lua Mod -> " + luaDest);

                // Copy native DLL cleanly (rename-stage if game holds handle)
                string dllSrc = Path.Combine(stagedNative, @"dlls\main.dll");
                if (File.Exists(dllSrc))
                {
                    string dllDestDir = Path.Combine(nativeDest, "dlls");
                    Directory.CreateDirectory(dllDestDir);
                    string dllDest = Path.Combine(dllDestDir, "main.dll");
                    string dllOld = Path.Combine(dllDestDir, "main.dll.old");
                    TryDeleteFile(dllOld);
                    try
                    {
                        File.Copy(dllSrc, dllDest, true);
                        log("[OK] Installed SC2_LobbyNative -> " + dllDest);
                    }
                    catch
                    {
                        if (File.Exists(dllDest)) File.Move(dllDest, dllOld);
                        File.Copy(dllSrc, dllDest, true);
                        log("[WARN] Game running: staged new main.dll (restart game to load).");
                    }
                }
            }
            finally
            {
                TryDeleteDir(stagingDir);
                if (dataBackup != null) TryDeleteDir(dataBackup);
            }
            setProg(90);

            // 5. Register mods in mods.txt
            string modsTxt = Path.Combine(st.ActiveModsDir, "mods.txt");
            RegisterModsTxt(modsTxt, log);
            setProg(100);
            log("[DONE] SC2 Custom Marathon Mod v" + Program.ModVersion + " installation complete!");
        }

        public static void Uninstall(string rawGameRoot, bool keepData, Action<string> log)
        {
            string root = NormalizeGameRoot(rawGameRoot);
            InstallStatus st = Inspect(root);
            if (!st.ValidGameDir)
                throw new InvalidOperationException("ShadowCorridor2\\Binaries\\Win64 not found: " + root);

            foreach (string relPak in new[] {
                @"ShadowCorridor2\Content\Paks\SC2_CustomMarathon_P.pak",
                @"ShadowCorridor2\Content\Paks\~mods\SC2_CustomMarathon_P.pak"
            })
            {
                string lp = Path.Combine(root, relPak);
                if (File.Exists(lp)) { TryDeleteFile(lp); log("[OK] Removed Pak: " + lp); }
            }

            foreach (string modsDir in new[] {
                Path.Combine(st.Win64Dir, "Mods"),
                Path.Combine(st.Win64Dir, @"ue4ss\Mods")
            })
            {
                if (!Directory.Exists(modsDir)) continue;
                string luaDir = Path.Combine(modsDir, "SC2_CustomMarathonMod");
                if (Directory.Exists(luaDir))
                {
                    if (keepData)
                    {
                        foreach (string f in Directory.GetFiles(luaDir)) TryDeleteFile(f);
                        foreach (string sub in Directory.GetDirectories(luaDir))
                        {
                            if (!Path.GetFileName(sub).Equals("Data", StringComparison.OrdinalIgnoreCase))
                                TryDeleteDir(sub);
                        }
                        log("[OK] Removed mod scripts (Data\\ preserved): " + luaDir);
                    }
                    else
                    {
                        TryDeleteDir(luaDir);
                        log("[OK] Removed mod folder: " + luaDir);
                    }
                }
                string natDir = Path.Combine(modsDir, "SC2_LobbyNative");
                if (Directory.Exists(natDir))
                {
                    TryDeleteDir(natDir);
                    log("[OK] Removed SC2_LobbyNative: " + natDir);
                }
                if (CleanModsTxt(Path.Combine(modsDir, "mods.txt")))
                    log("[OK] Cleaned mods.txt in " + modsDir);
            }
            log("[DONE] Uninstall complete.");
        }

        private static void RegisterModsTxt(string modsTxtPath, Action<string> log)
        {
            var lines = File.Exists(modsTxtPath)
                ? new List<string>(File.ReadAllLines(modsTxtPath, Encoding.UTF8))
                : new List<string>();

            foreach (string modName in new[] { "SC2_LobbyNative", "SC2_CustomMarathonMod" })
            {
                var rx = new Regex(@"^\s*" + Regex.Escape(modName) + @"\s*:", RegexOptions.IgnoreCase);
                int idx = lines.FindIndex(l => rx.IsMatch(l));
                if (idx >= 0)
                {
                    lines[idx] = modName + " : 1";
                    log("[OK] Verified " + modName + " : 1 in mods.txt");
                }
                else
                {
                    int insertAt = lines.FindIndex(l =>
                        Regex.IsMatch(l, @"^\s*(SC2_CustomMarathonMod|Keybinds)\s*:", RegexOptions.IgnoreCase));
                    if (insertAt >= 0) lines.Insert(insertAt, modName + " : 1");
                    else lines.Add(modName + " : 1");
                    log("[OK] Registered " + modName + " : 1 in mods.txt");
                }
            }
            File.WriteAllLines(modsTxtPath, lines.ToArray(), new UTF8Encoding(false));
        }

        private static bool CleanModsTxt(string modsTxtPath)
        {
            if (!File.Exists(modsTxtPath)) return false;
            var orig = File.ReadAllLines(modsTxtPath, Encoding.UTF8);
            var filtered = new List<string>();
            bool changed = false;
            foreach (string l in orig)
            {
                if (Regex.IsMatch(l, @"^\s*(SC2_CustomMarathonMod|SC2_LobbyNative)\s*:", RegexOptions.IgnoreCase))
                    changed = true;
                else
                    filtered.Add(l);
            }
            if (changed)
                File.WriteAllLines(modsTxtPath, filtered.ToArray(), new UTF8Encoding(false));
            return changed;
        }

        private static void ExtractZipPreserveSettings(string zipPath, string destDir)
        {
            using (var archive = ZipFile.OpenRead(zipPath))
            {
                foreach (ZipArchiveEntry entry in archive.Entries)
                {
                    if (string.IsNullOrEmpty(entry.FullName)) continue;
                    string rel = entry.FullName.Replace('/', '\\');
                    string outPath = Path.GetFullPath(Path.Combine(destDir, rel));
                    if (!outPath.StartsWith(Path.GetFullPath(destDir), StringComparison.OrdinalIgnoreCase)) continue;
                    if (entry.FullName.EndsWith("/") || entry.FullName.EndsWith("\\"))
                    {
                        Directory.CreateDirectory(outPath);
                        continue;
                    }
                    // Preserve existing UE4SS-settings.ini & mods.txt if user already customized them
                    string fname = Path.GetFileName(outPath);
                    if ((fname.Equals("UE4SS-settings.ini", StringComparison.OrdinalIgnoreCase) ||
                         fname.Equals("mods.txt", StringComparison.OrdinalIgnoreCase)) && File.Exists(outPath))
                        continue;
                    Directory.CreateDirectory(Path.GetDirectoryName(outPath));
                    entry.ExtractToFile(outPath, true);
                }
            }
        }

        private static void ExtractZipArchive(ZipArchive archive, string destDir)
        {
            Directory.CreateDirectory(destDir);
            string fullDest = Path.GetFullPath(destDir);
            foreach (ZipArchiveEntry entry in archive.Entries)
            {
                if (string.IsNullOrEmpty(entry.FullName)) continue;
                string rel = entry.FullName.Replace('/', '\\');
                string outPath = Path.GetFullPath(Path.Combine(fullDest, rel));
                if (!outPath.StartsWith(fullDest, StringComparison.OrdinalIgnoreCase)) continue;
                if (entry.FullName.EndsWith("/") || entry.FullName.EndsWith("\\"))
                {
                    Directory.CreateDirectory(outPath);
                    continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(outPath));
                entry.ExtractToFile(outPath, true);
            }
        }

        private static void CopyDirectory(string src, string dst)
        {
            Directory.CreateDirectory(dst);
            foreach (string file in Directory.GetFiles(src))
                File.Copy(file, Path.Combine(dst, Path.GetFileName(file)), true);
            foreach (string dir in Directory.GetDirectories(src))
                CopyDirectory(dir, Path.Combine(dst, Path.GetFileName(dir)));
        }

        private static void TryDeleteFile(string path)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { }
        }

        private static void TryDeleteDir(string path)
        {
            try { if (Directory.Exists(path)) Directory.Delete(path, true); } catch { }
        }
    }

    internal sealed class MainForm : Form
    {
        private Label _lblTitle;
        private Label _lblSubtitle;
        private Button _btnLang;
        private Label _lblPath;
        private TextBox _txtPath;
        private Button _btnBrowse;
        private Label _lblStatus;
        private CheckBox _chkUe4ss;
        private CheckBox _chkKeepData;
        private ProgressBar _prog;
        private TextBox _txtLog;
        private Button _btnInstall;
        private Button _btnUninstall;
        private LinkLabel _lnkRepo;
        private bool _busy;

        public MainForm()
        {
            InitializeUI();
            ApplyLocale();
            string detected = InstallerEngine.AutoDetectGameRoot();
            if (!string.IsNullOrWhiteSpace(detected))
                _txtPath.Text = detected;
            RefreshStatus();
        }

        private void InitializeUI()
        {
            Text = "SC2 Custom Marathon Mod v" + Program.ModVersion;
            Size = new Size(640, 500);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(24, 24, 30);
            ForeColor = Color.FromArgb(236, 236, 242);
            Font = new Font("Malgun Gothic", 9.5f, FontStyle.Regular);

            _lblTitle = new Label
            {
                Location = new Point(22, 16),
                Size = new Size(490, 28),
                Font = new Font("Malgun Gothic", 13.5f, FontStyle.Bold),
                ForeColor = Color.FromArgb(255, 224, 150)
            };
            Controls.Add(_lblTitle);

            _btnLang = new Button
            {
                Location = new Point(526, 16),
                Size = new Size(84, 26),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(44, 44, 54),
                ForeColor = Color.White,
                Cursor = Cursors.Hand
            };
            _btnLang.FlatAppearance.BorderColor = Color.FromArgb(80, 80, 96);
            _btnLang.Click += (s, e) =>
            {
                Loc.Lang = (Loc.Lang == "ko") ? "en" : (Loc.Lang == "en" ? "ja" : "ko");
                ApplyLocale();
                RefreshStatus();
            };
            Controls.Add(_btnLang);

            _lblSubtitle = new Label
            {
                Location = new Point(22, 46),
                Size = new Size(588, 22),
                ForeColor = Color.FromArgb(178, 182, 196)
            };
            Controls.Add(_lblSubtitle);

            _lblPath = new Label { Location = new Point(22, 82), Size = new Size(588, 20) };
            Controls.Add(_lblPath);

            _txtPath = new TextBox
            {
                Location = new Point(22, 105),
                Size = new Size(484, 26),
                BackColor = Color.FromArgb(36, 36, 44),
                ForeColor = Color.White,
                BorderStyle = BorderStyle.FixedSingle
            };
            _txtPath.TextChanged += (s, e) => RefreshStatus();
            Controls.Add(_txtPath);

            _btnBrowse = new Button
            {
                Location = new Point(514, 104),
                Size = new Size(96, 28),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(52, 54, 68),
                ForeColor = Color.White,
                Cursor = Cursors.Hand
            };
            _btnBrowse.FlatAppearance.BorderColor = Color.FromArgb(88, 90, 110);
            _btnBrowse.Click += OnBrowse;
            Controls.Add(_btnBrowse);

            _lblStatus = new Label
            {
                Location = new Point(22, 138),
                Size = new Size(588, 40),
                ForeColor = Color.FromArgb(160, 225, 175)
            };
            Controls.Add(_lblStatus);

            _chkUe4ss = new CheckBox
            {
                Location = new Point(22, 184),
                Size = new Size(588, 24),
                Checked = true,
                ForeColor = Color.FromArgb(228, 228, 236)
            };
            Controls.Add(_chkUe4ss);

            _chkKeepData = new CheckBox
            {
                Location = new Point(22, 210),
                Size = new Size(588, 24),
                Checked = true,
                ForeColor = Color.FromArgb(196, 200, 212)
            };
            Controls.Add(_chkKeepData);

            _prog = new ProgressBar
            {
                Location = new Point(22, 242),
                Size = new Size(588, 18),
                Minimum = 0,
                Maximum = 100
            };
            Controls.Add(_prog);

            _txtLog = new TextBox
            {
                Location = new Point(22, 268),
                Size = new Size(588, 128),
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Vertical,
                BackColor = Color.FromArgb(16, 16, 22),
                ForeColor = Color.FromArgb(204, 214, 224),
                Font = new Font("Consolas", 8.8f),
                BorderStyle = BorderStyle.FixedSingle
            };
            Controls.Add(_txtLog);

            _btnInstall = new Button
            {
                Location = new Point(22, 410),
                Size = new Size(210, 38),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(46, 136, 86),
                ForeColor = Color.White,
                Font = new Font("Malgun Gothic", 10.5f, FontStyle.Bold),
                Cursor = Cursors.Hand
            };
            _btnInstall.FlatAppearance.BorderSize = 0;
            _btnInstall.Click += OnInstall;
            Controls.Add(_btnInstall);

            _btnUninstall = new Button
            {
                Location = new Point(242, 410),
                Size = new Size(150, 38),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(128, 48, 52),
                ForeColor = Color.White,
                Font = new Font("Malgun Gothic", 9.8f, FontStyle.Bold),
                Cursor = Cursors.Hand
            };
            _btnUninstall.FlatAppearance.BorderSize = 0;
            _btnUninstall.Click += OnUninstall;
            Controls.Add(_btnUninstall);

            _lnkRepo = new LinkLabel
            {
                Location = new Point(406, 420),
                Size = new Size(204, 22),
                TextAlign = ContentAlignment.MiddleRight,
                LinkColor = Color.FromArgb(130, 188, 255),
                ActiveLinkColor = Color.White,
                Text = "github.com/Slibul/SC2-c-mod"
            };
            _lnkRepo.LinkClicked += (s, e) =>
            {
                try { Process.Start(new ProcessStartInfo(Program.RepoUrl) { UseShellExecute = true }); } catch { }
            };
            Controls.Add(_lnkRepo);
        }

        private void ApplyLocale()
        {
            Text = Loc.T(
                "그림자 복도 2 커스텀 마라톤·멀티 확장 모드 v" + Program.ModVersion + " 설치",
                "SC2 Custom Marathon & Multi Mod v" + Program.ModVersion + " Installer",
                "影廊2 カスタムマラソン・マルチ拡張MOD v" + Program.ModVersion + " インストーラー");
            _lblTitle.Text = Loc.T(
                "SC2 커스텀 마라톤 · 기믹 · 멀티 확장 모드 v" + Program.ModVersion,
                "SC2 Custom Marathon & Multi Mod v" + Program.ModVersion,
                "SC2 カスタムマラソン・ギミック・マルチ拡張 v" + Program.ModVersion);
            _lblSubtitle.Text = Loc.T(
                "호스트만 설치해도 바닐라 게스트 호환 · 기존 설정(Data) 자동 보존",
                "Vanilla-guest compatible (Host-only install) · Preserves existing Data\\ settings",
                "ホストのみ導入でバニラゲスト対応 ・ 既存設定(Data)を自動保持");
            _btnLang.Text = (Loc.Lang == "ko") ? "한국어" : (Loc.Lang == "ja" ? "日本語" : "English");
            _lblPath.Text = Loc.T(
                "Shadow Corridor 2 설치 폴더 (Steam):",
                "Shadow Corridor 2 Install Folder (Steam):",
                "Shadow Corridor 2 インストールフォルダ (Steam):");
            _btnBrowse.Text = Loc.T("찾아보기...", "Browse...", "参照...");
            _chkUe4ss.Text = Loc.T(
                "UE4SS v4.0.0 미설치 시 공식 버전 자동 다운로드 및 설치 (추천)",
                "Auto-download & install official UE4SS v4.0.0 if missing (Recommended)",
                "UE4SS v4.0.0 未導入時に公式版を自動ダウンロード・導入 (推奨)");
            _chkKeepData.Text = Loc.T(
                "제거(Uninstall) 시 기존 설정·기록(Data 폴더) 보존",
                "Keep saved config & records (Data folder) when uninstalling",
                "アンインストール時に既存設定・記録(Data)を保持する");
            _btnInstall.Text = Loc.T("모드 설치 / 업데이트", "Install / Update Mod", "インストール / 更新");
            _btnUninstall.Text = Loc.T("모드 제거", "Uninstall", "アンインストール");
        }

        private void RefreshStatus()
        {
            InstallStatus st = InstallerEngine.Inspect(_txtPath.Text);
            if (!st.ValidGameDir)
            {
                _lblStatus.ForeColor = Color.FromArgb(255, 145, 130);
                _lblStatus.Text = Loc.T(
                    "ShadowCorridor2 폴더를 찾지 못했습니다. [찾아보기]로 Steam 게임 폴더를 선택하세요.",
                    "ShadowCorridor2 folder not found. Click [Browse] to select your Steam game folder.",
                    "ShadowCorridor2フォルダが見つかりません。[参照]から選択してください。");
                _btnInstall.Enabled = false;
                _btnUninstall.Enabled = false;
                return;
            }

            string ue4ssTxt = (st.Ue4ssLayout == "none")
                ? Loc.T("UE4SS: 미설치 (설치 시 v4.0.0 자동 설치)", "UE4SS: Not installed (will auto-install v4.0.0)", "UE4SS: 未導入 (v4.0.0を自動導入)")
                : Loc.T("UE4SS: 감지됨 (" + st.Ue4ssLayout + ")", "UE4SS: Detected (" + st.Ue4ssLayout + ")", "UE4SS: 検出済み (" + st.Ue4ssLayout + ")");
            string modTxt = st.ModInstalled
                ? Loc.T("모드 상태: 설치됨 (업데이트 가능)", "Mod: Installed (ready to update)", "MOD: 導入済み (更新可能)")
                : Loc.T("모드 상태: 미설치", "Mod: Not installed", "MOD: 未導入");
            string warnRun = st.GameRunning
                ? "\r\n" + Loc.T("※ 게임 실행 중 감지됨 — 설치 후 게임을 재시작해 주세요.", "Note: Game is running — restart game after installing.", "※ ゲーム起動中 — 導入後に再起動してください。")
                : "";

            _lblStatus.ForeColor = st.GameRunning ? Color.FromArgb(255, 215, 120) : Color.FromArgb(145, 230, 170);
            _lblStatus.Text = ue4ssTxt + "  |  " + modTxt + warnRun;
            _btnInstall.Enabled = !_busy;
            _btnUninstall.Enabled = !_busy && (st.ModInstalled || st.NativeInstalled);
        }

        private void AppendLog(string line)
        {
            if (InvokeRequired) { BeginInvoke(new Action<string>(AppendLog), line); return; }
            _txtLog.AppendText(line + Environment.NewLine);
        }

        private void SetProgress(int val)
        {
            if (InvokeRequired) { BeginInvoke(new Action<int>(SetProgress), val); return; }
            _prog.Value = Math.Max(0, Math.Min(100, val));
        }

        private void SetBusy(bool busy)
        {
            _busy = busy;
            _txtPath.Enabled = !busy;
            _btnBrowse.Enabled = !busy;
            _chkUe4ss.Enabled = !busy;
            _chkKeepData.Enabled = !busy;
            _btnInstall.Enabled = !busy;
            _btnUninstall.Enabled = !busy;
        }

        private void OnBrowse(object sender, EventArgs e)
        {
            using (var dlg = new FolderBrowserDialog())
            {
                dlg.Description = _lblPath.Text;
                if (Directory.Exists(_txtPath.Text)) dlg.SelectedPath = _txtPath.Text;
                if (dlg.ShowDialog(this) == DialogResult.OK)
                    _txtPath.Text = InstallerEngine.NormalizeGameRoot(dlg.SelectedPath);
            }
        }

        private async void OnInstall(object sender, EventArgs e)
        {
            string path = _txtPath.Text;
            bool autoUe4ss = _chkUe4ss.Checked;
            _txtLog.Clear();
            SetProgress(0);
            SetBusy(true);
            try
            {
                await Task.Run(() => InstallerEngine.Install(path, autoUe4ss, AppendLog, SetProgress));
                MessageBox.Show(this,
                    Loc.T("SC2 커스텀 마라톤 모드 v" + Program.ModVersion + " 설치가 완료되었습니다!\n이제 그림자 복도 2를 실행하세요.",
                          "SC2 Custom Marathon Mod v" + Program.ModVersion + " installed successfully!\nYou can now launch Shadow Corridor 2.",
                          "SC2 カスタムマラソンMOD v" + Program.ModVersion + " の導入が完了しました！\n影廊2を起動してください。"),
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                AppendLog("[ERROR] " + ex.Message);
                MessageBox.Show(this, ex.Message, "Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally
            {
                SetBusy(false);
                RefreshStatus();
            }
        }

        private async void OnUninstall(object sender, EventArgs e)
        {
            string path = _txtPath.Text;
            bool keepData = _chkKeepData.Checked;
            _txtLog.Clear();
            SetProgress(0);
            SetBusy(true);
            try
            {
                await Task.Run(() => InstallerEngine.Uninstall(path, keepData, AppendLog));
                SetProgress(100);
                MessageBox.Show(this,
                    Loc.T("모드 제거가 완료되었습니다.", "Mod uninstalled cleanly.", "MODのアンインストールが完了しました。"),
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                AppendLog("[ERROR] " + ex.Message);
                MessageBox.Show(this, ex.Message, "Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally
            {
                SetBusy(false);
                RefreshStatus();
            }
        }
    }
}
