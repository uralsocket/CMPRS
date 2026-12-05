using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using Newtonsoft.Json.Linq;

namespace Cmprs
{
    public sealed class CompressionResult
    {
        public string Status, Message, Output;
        public long InputBytes, OutputBytes;
    }

    public sealed class MediaFailure : Exception
    {
        public readonly string Code;
        public MediaFailure(string code) : base(code) { Code = code; }
    }

    // No logs, disk queue or shell command execution. Temporary analysis clips are cleaned up.
    public sealed class CompressionEngine
    {
        readonly string ffmpeg, ffprobe;
        readonly int probeTimeout, encodeIdleTimeout;
        bool analyzing; double analysisProgress;
        public Action<string, double> Progress = delegate { };
        void Report(string stage, double fraction) { Progress(analyzing ? "analyzing" : stage, analyzing ? analysisProgress * .12 : stage == "encoding" ? .12 + fraction * .85 : fraction); }

        public CompressionEngine(string bin, int probeTimeout = 60000, int encodeIdleTimeout = 300000)
        {
            ffmpeg = Path.Combine(bin, "ffmpeg" + (Environment.OSVersion.Platform == PlatformID.Win32NT ? ".exe" : ""));
            ffprobe = Path.Combine(bin, "ffprobe" + (Environment.OSVersion.Platform == PlatformID.Win32NT ? ".exe" : ""));
            this.probeTimeout = probeTimeout; this.encodeIdleTimeout = encodeIdleTimeout;
        }

        // CommandLineToArgvW/CRT quoting, including trailing backslashes. No cmd.exe involved.
        public static string Quote(string value)
        {
            var b = new StringBuilder("\""); int slash = 0;
            foreach (char c in value)
            {
                if (c == '\\') { slash++; continue; }
                b.Append('\\', c == '"' ? slash * 2 + 1 : slash); b.Append(c); slash = 0;
            }
            return b.Append('\\', slash * 2).Append('"').ToString();
        }

        string Run(string binary, IList<string> args, CancellationToken token, bool probe, double duration = 0, double frames = 0)
        {
            token.ThrowIfCancellationRequested();
            var psi = new ProcessStartInfo(binary, string.Join(" ", args.Select(Quote))) {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true,
                RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };
            var output = new StringBuilder();
            long activity = Stopwatch.GetTimestamp();
            double bestTime = -1, bestFrames = -1, bestBytes = -1;
            Exception readError = null;
            using (var process = new Process { StartInfo = psi })
            {
                process.Start();
                try { process.PriorityClass = ProcessPriorityClass.BelowNormal; } catch { }
                var stdout = new Thread(() => {
                    try
                    {
                        if (probe)
                        {
                            var chars = new char[4096]; int n;
                            while ((n = process.StandardOutput.Read(chars, 0, chars.Length)) > 0)
                            {
                                if (output.Length + n > 8 * 1024 * 1024) throw new MediaFailure("probe-large");
                                output.Append(chars, 0, n);
                            }
                        }
                        else
                        {
                            string line;
                            while ((line = process.StandardOutput.ReadLine()) != null)
                            {
                                int eq = line.IndexOf('='); if (eq < 0) continue;
                                string key = line.Substring(0, eq); double v;
                                if (!double.TryParse(line.Substring(eq + 1), NumberStyles.Float, CultureInfo.InvariantCulture, out v)) continue;
                                bool advanced = false;
                                if (key == "out_time_us" && v > bestTime) { bestTime = v; advanced = true; }
                                if (key == "frame" && v > bestFrames) { bestFrames = v; advanced = true; }
                                if (key == "total_size" && v > bestBytes) { bestBytes = v; advanced = true; }
                                if (advanced)
                                {
                                    Interlocked.Exchange(ref activity, Stopwatch.GetTimestamp());
                                    // Mux timestamps can stall or lead the video when other tracks are copied.
                                    double pct = frames > 0 ? Math.Max(0, bestFrames) / frames : duration > 0 ? Math.Max(0, bestTime) / 1e6 / duration : 0;
                                    Report("encoding", Math.Min(.97, Math.Max(0, pct) * .97));
                                }
                            }
                        }
                    }
                    catch (Exception e) { readError = e; }
                }) { IsBackground = true };
                var stderr = new Thread(() => {
                    try { var discard = new char[4096]; while (process.StandardError.Read(discard, 0, discard.Length) > 0) { } }
                    catch (IOException) { } catch (ObjectDisposedException) { }
                }) { IsBackground = true };
                stdout.Start(); stderr.Start();
                string failure = null;
                try
                {
                    while (!process.WaitForExit(100))
                    {
                        if (token.IsCancellationRequested) { failure = "cancelled"; break; }
                        if (readError != null) { failure = "read"; break; }
                        double elapsed = (Stopwatch.GetTimestamp() - Interlocked.Read(ref activity)) * 1000.0 / Stopwatch.Frequency;
                        if (elapsed > (probe ? probeTimeout : encodeIdleTimeout)) { failure = probe ? "probe-timeout" : "encode-timeout"; break; }
                    }
                }
                finally
                {
                    if (failure != null) { try { if (!process.HasExited) process.Kill(); } catch { } }
                    if (!process.WaitForExit(10000)) { try { process.Kill(); } catch { } }
                    stdout.Join(5000); stderr.Join(5000);
                }
                token.ThrowIfCancellationRequested();
                if (failure != null) throw new MediaFailure(failure);
                if (readError != null) throw new MediaFailure("read");
                if (process.ExitCode != 0) throw new MediaFailure(probe ? "probe" : "encode");
                return output.ToString();
            }
        }

        JObject Probe(string path, CancellationToken token)
        {
            var info = JObject.Parse(Run(ffprobe, new[] { "-v", "error", "-protocol_whitelist", "file,pipe", "-show_streams", "-show_format", "-show_chapters", "-of", "json", path }, token, true));
            var video = Streams(info, "video");
            for (int i = 0; i < video.Count; i++) {
                if (!new[] { "smpte2084", "arib-std-b67" }.Contains(Text(video[i], "color_transfer"))) continue;
                var doc = JObject.Parse(Run(ffprobe, new[] { "-v", "error", "-read_intervals", "%+#16", "-select_streams", "v:" + i, "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", path }, token, true));
                var side = video[i]["side_data_list"] as JArray ?? new JArray();
                foreach (var data in doc["frames"]?.FirstOrDefault()?["side_data_list"] ?? new JArray()) {
                    string type = Text(data, "side_data_type").ToLowerInvariant();
                    if ((type.Contains("mastering display") || type.Contains("content light") || type.Contains("smpte2094")) && !side.Any(v => Text(v, "side_data_type") == Text(data, "side_data_type"))) side.Add(data.DeepClone());
                }
                video[i]["side_data_list"] = side;
            }
            return info;
        }
        static string Text(JToken t, string key) { return (string)t[key] ?? ""; }
        static double Number(JToken t, string key) { double n; return double.TryParse(Text(t, key), NumberStyles.Float, CultureInfo.InvariantCulture, out n) ? n : 0; }
        static List<JToken> Streams(JObject info, string type) { return (info["streams"] ?? new JArray()).Where(s => Text(s, "codec_type") == type).ToList(); }
        static bool Cover(JToken s) { return (int?)s["disposition"]?["attached_pic"] == 1; }
        static bool Known(string s) { return s != "" && s != "unknown" && s != "N/A"; }
        static double Rotation(JToken s) { return (s["side_data_list"] ?? new JArray()).Select(d => (double?)d["rotation"]).FirstOrDefault(v => v.HasValue) ?? 0; }

        static string PixelFormat(JToken stream, bool allow8Bit) { return AutoCompression.Plans(stream)[0].Pixel; }

        public static List<string> BuildArguments(JObject source, string input, string temporary, bool allow8Bit, List<VideoPlan> selected = null, bool noBFrames = false)
        {
            var video = Streams(source, "video");
            if (!video.Any(s => !Cover(s))) throw new MediaFailure("no-video");
            var args = new List<string> { "-hide_banner", "-nostdin", "-n", "-loglevel", "error", "-xerror", "-noautorotate", "-protocol_whitelist", "file,pipe", "-i", input,
                "-map", "0", "-map_metadata", "0", "-map_chapters", "0", "-copy_unknown", "-c", "copy" };
            int actual = 0;
            for (int i = 0; i < video.Count; i++) {
                if (Cover(video[i])) continue;
                var plan = selected == null ? AutoCompression.Plans(video[i])[0] : selected[actual];
                args.AddRange(plan.Arguments(i, noBFrames)); actual++;
            }
            var audio = Streams(source, "audio");
            for (int i = 0; i < audio.Count; i++)
                if (Text(audio[i], "codec_name") != "aac") args.AddRange(new[] { "-c:a:" + i, "aac", "-b:a:" + i, Math.Min(512, Math.Max(1, Number(audio[i], "channels")) * 96).ToString(CultureInfo.InvariantCulture) + "k" });
            if (Streams(source, "subtitle").Any(s => Text(s, "codec_name") != "mov_text")) throw new MediaFailure("subtitles");
            args.AddRange(new[] { "-movflags", "+faststart+use_metadata_tags", "-progress", "pipe:1", "-nostats", "-f", "mov", temporary });
            return args;
        }

        static string DisplayField(string f) { return f == "tt" || f == "bt" ? "top" : f == "bb" || f == "tb" ? "bottom" : f; }
        static void Validate(JObject source, JObject dest)
        {
            var a = Streams(source, "video").Where(s => !Cover(s)).ToList();
            var b = Streams(dest, "video").Where(s => !Cover(s)).ToList();
            if (a.Count != b.Count) throw new MediaFailure("validation");
            for (int i = 0; i < a.Count; i++)
            {
                foreach (string key in new[] { "width", "height", "sample_aspect_ratio", "color_space", "color_transfer", "color_primaries", "color_range" })
                    if (Known(Text(a[i], key)) && Text(a[i], key) != Text(b[i], key)) throw new MediaFailure("validation");
                if (Known(Text(a[i], "field_order")) && DisplayField(Text(a[i], "field_order")) != DisplayField(Text(b[i], "field_order"))) throw new MediaFailure("validation");
                if (Number(a[i], "nb_frames") > 0 && Number(b[i], "nb_frames") > 0 && Number(a[i], "nb_frames") != Number(b[i], "nb_frames")) throw new MediaFailure("timing");
                if (Number(a[i], "duration") > 0 && Number(b[i], "duration") > 0 && Math.Abs(Number(a[i], "duration") - Number(b[i], "duration")) > .002) throw new MediaFailure("timing");
                if (Math.Abs(Rotation(a[i]) - Rotation(b[i])) > .01 || Text(b[i], "pix_fmt") != PixelFormat(a[i], true)) throw new MediaFailure("validation");
                var plan = AutoCompression.Plans(a[i])[0];
                if (plan.Dolby && !(b[i]["side_data_list"] ?? new JArray()).Any(v => Text(v, "side_data_type").ToLowerInvariant().Contains("dovi"))) throw new MediaFailure("hdr-metadata");
                foreach (var side in a[i]["side_data_list"] ?? new JArray()) {
                    if (!new[] { "Mastering display metadata", "Content light level metadata" }.Contains(Text(side, "side_data_type"))) continue;
                    var same = (b[i]["side_data_list"] ?? new JArray()).FirstOrDefault(v => Text(v, "side_data_type") == Text(side, "side_data_type"));
                    if (same == null || ((JObject)side).Properties().Any(v => Text(side, v.Name) != Text(same, v.Name))) throw new MediaFailure("hdr-metadata");
                }
            }
            a = Streams(source, "audio"); b = Streams(dest, "audio");
            if (a.Count != b.Count || Streams(source, "subtitle").Count != Streams(dest, "subtitle").Count) throw new MediaFailure("validation");
            for (int i = 0; i < a.Count; i++)
                foreach (string key in new[] { "sample_rate", "channels" })
                    if (Text(a[i], key) != Text(b[i], key)) throw new MediaFailure("validation");
        }

        public CompressionResult Compress(string input, bool allow8Bit, CancellationToken token)
        {
            var result = new CompressionResult(); string temporary = null, sampleFolder = null;
            try
            {
                token.ThrowIfCancellationRequested(); input = Path.GetFullPath(input);
                var file = new FileInfo(input); result.InputBytes = file.Length;
                if ((file.Attributes & FileAttributes.Directory) != 0) throw new MediaFailure("file");
                Progress("inspecting", 0);
                JObject source = Probe(input, token);
                temporary = Path.Combine(file.DirectoryName, ".CMPRS-" + Guid.NewGuid().ToString("N") + ".mov");
                var video = Streams(source, "video");
                sampleFolder = Path.Combine(Path.GetTempPath(), "CMPRS-analysis-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(sampleFolder);
                var selected = new List<VideoPlan>(); int count = video.Count(v => !Cover(v));
                analyzing = true;
                for (int i = 0; i < video.Count; i++) {
                    if (Cover(video[i])) continue;
                    analysisProgress = (double)selected.Count / Math.Max(1, count); Report("analyzing", 0);
                    var plan = AutoCompression.Choose(input, video[i], i, Number(source["format"] ?? new JObject(), "duration"), sampleFolder,
                        (tool, parameters, capture) => Run(tool == "ffmpeg" ? ffmpeg : ffprobe, parameters, token, capture, 0, 0),
                        value => { analysisProgress = (selected.Count + value) / Math.Max(1, count); Report("analyzing", 0); }, token);
                    selected.Add(plan);
                }
                analyzing = false;
                var args = BuildArguments(source, input, temporary, true, selected);
                var first = Streams(source, "video").First(s => !Cover(s));
                Progress("encoding", 0);
                try { Run(ffmpeg, args, token, false, Number(source["format"] ?? new JObject(), "duration"), Number(first, "nb_frames")); }
                catch (MediaFailure) {
                    token.ThrowIfCancellationRequested();
                    if (!selected.Any(p => p.Dolby)) throw;
                    try { File.Delete(temporary); } catch { }
                    selected = selected.Select(p => p.Dolby ? new VideoPlan { Codec = "copy", Crf = 0, Pixel = Text(p.Stream, "pix_fmt"), Hdr = p.Hdr, Dolby = true, Stream = p.Stream } : p).ToList();
                    args = BuildArguments(source, input, temporary, true, selected);
                    Run(ffmpeg, args, token, false, Number(source["format"] ?? new JObject(), "duration"), Number(first, "nb_frames"));
                }
                Progress("verifying", .98);
                JObject dest = Probe(temporary, token);
                try { Validate(source, dest); }
                catch (MediaFailure e) {
                    if (e.Code == "hdr-metadata" && selected.Any(p => p.Dolby && p.Codec != "copy")) {
                        File.Delete(temporary);
                        selected = selected.Select(p => p.Dolby ? new VideoPlan { Codec = "copy", Crf = 0, Pixel = Text(p.Stream, "pix_fmt"), Hdr = p.Hdr, Dolby = true, Stream = p.Stream } : p).ToList();
                        args = BuildArguments(source, input, temporary, true, selected);
                        Run(ffmpeg, args, token, false, Number(source["format"] ?? new JObject(), "duration"), Number(first, "nb_frames"));
                        dest = Probe(temporary, token); Validate(source, dest);
                    } else {
                    if (e.Code != "timing") throw;
                    File.Delete(temporary);
                    var retry = new List<string>(args); int pos = retry.IndexOf("-movflags");
                    for (int i = 0; i < video.Count; i++) if (!Cover(video[i])) { retry.InsertRange(pos, new[] { "-bf:v:" + i, "0" }); pos += 2; }
                    Run(ffmpeg, retry, token, false, Number(source["format"] ?? new JObject(), "duration"), Number(first, "nb_frames"));
                    dest = Probe(temporary, token); Validate(source, dest);
                    }
                }
                result.OutputBytes = new FileInfo(temporary).Length;
                if (result.OutputBytes <= 0) throw new MediaFailure("empty");
                if (result.OutputBytes >= result.InputBytes) { result.Status = "skipped"; result.Message = "larger"; return result; }
                token.ThrowIfCancellationRequested();
                string stem = "CMPRS-" + Path.GetFileNameWithoutExtension(input);
                // Same-volume move publishes atomically and never overwrites an existing file.
                for (int suffix = 1; ; suffix++)
                {
                    string output = Path.Combine(file.DirectoryName, stem + (suffix == 1 ? "" : " (" + suffix + ")") + ".mov");
                    try { File.Move(temporary, output); result.Output = output; break; }
                    catch (IOException) { if (!File.Exists(output) && !Directory.Exists(output)) throw; }
                    token.ThrowIfCancellationRequested();
                }
                result.Status = "ok"; Progress("complete", 1); return result;
            }
            catch (OperationCanceledException) { result.Status = "cancelled"; return result; }
            catch (MediaFailure e) { result.Status = e.Code == "depth" ? "needs-consent" : new[] { "hdr", "alpha", "pixel", "odd", "subtitles" }.Contains(e.Code) ? "skipped" : "error"; result.Message = e.Code; return result; }
            catch (UnauthorizedAccessException) { result.Status = "error"; result.Message = "permission"; return result; }
            catch (IOException) { result.Status = "error"; result.Message = "io"; return result; }
            catch (Exception) { result.Status = "error"; result.Message = "unexpected"; return result; }
            finally { analyzing = false; if (temporary != null) { try { File.Delete(temporary); } catch { } } if (sampleFolder != null) { try { Directory.Delete(sampleFolder, true); } catch { } } }
        }
    }
}
