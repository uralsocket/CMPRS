using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using Newtonsoft.Json.Linq;
namespace Cmprs
{
    public sealed class VideoPlan
    {
        public string Codec, Pixel; public int Crf; public bool Hdr, Dolby; public JToken Stream;
        public List<string> Arguments(int index, bool noBFrames = false)
        {
            string n = ":v:" + index; if (Codec == "copy") return new List<string> { "-c" + n, "copy" }; bool hevc = Codec == "libx265";
            var args = new List<string> { "-c"+n, Codec, "-crf"+n, Crf.ToString(), "-preset"+n, "slow", "-b"+n, "0", "-pix_fmt"+n, Pixel, "-fps_mode"+n, "passthrough", "-enc_time_base"+n, "demux" };
            if (hevc) args.AddRange(new[] { "-tag"+n, "hvc1", "-profile"+n, Pixel.Contains("10") ? "main10" : "main" });
            if (noBFrames) args.AddRange(new[] { "-bf"+n, "0" });
            foreach (var pair in new[] { new[] { "color_range", "color_range" }, new[] { "color_space", "colorspace" }, new[] { "color_transfer", "color_trc" }, new[] { "color_primaries", "color_primaries" } }) {
                string value = AutoCompression.Text(Stream, pair[0]); if (value != "" && value != "unknown" && value != "N/A" && value != "gbr") args.AddRange(new[] { "-"+pair[1]+n, value });
            }
            string range = AutoCompression.Text(Stream, "color_range"), field = AutoCompression.Text(Stream, "field_order");
            if (range == "pc" || range == "tv") args.AddRange(new[] { "-bsf"+n, (hevc ? "hevc" : "h264") + "_metadata=video_full_range_flag=" + (range == "pc" ? "1" : "0") });
            if (hevc) {
                var parameters = new List<string> { "log-level=error", "pools=4", "frame-threads=2" };
                if (Hdr) parameters.Add("repeat-headers=1");
                if (AutoCompression.Text(Stream, "color_transfer") == "smpte2084") parameters.AddRange(new[] { "hdr10=1", "hdr10-opt=1" });
                if (range == "pc") parameters.Add("range=full");
                foreach (var side in Stream["side_data_list"] ?? new JArray()) {
                    string type = AutoCompression.Text(side,"side_data_type").ToLowerInvariant();
                    Func<string,double,string> scaled = (key,scale)=>Math.Round(AutoCompression.Number(side,key)*scale).ToString(CultureInfo.InvariantCulture);
                    if(type.Contains("mastering display")) parameters.Add("master-display=G("+scaled("green_x",50000)+","+scaled("green_y",50000)+")B("+scaled("blue_x",50000)+","+scaled("blue_y",50000)+")R("+scaled("red_x",50000)+","+scaled("red_y",50000)+")WP("+scaled("white_point_x",50000)+","+scaled("white_point_y",50000)+")L("+scaled("max_luminance",10000)+","+scaled("min_luminance",10000)+")");
                    if(type.Contains("content light"))parameters.Add("max-cll="+AutoCompression.Text(side,"max_content")+","+AutoCompression.Text(side,"max_average"));
                }
                if (new[] { "tt", "bb", "tb", "bt" }.Contains(field)) parameters.Add("interlace=" + (field == "tt" || field == "bt" ? "tff" : "bff"));
                args.AddRange(new[] { "-x265-params"+n, string.Join(":", parameters) });
                if(Dolby)args.AddRange(new[]{"-dolbyvision"+n,"1"});
            } else if(new[]{"tt","bb","tb","bt"}.Contains(field)) args.AddRange(new[]{"-flags"+n,"+ilme+ildct","-x264-params"+n,field=="tt"||field=="bt"?"tff=1":"bff=1"});
            return args;
        }
    }
    public static class AutoCompression
    {
        public static string Text(JToken value,string key){return (string)value[key]??"";}
        public static double Number(JToken value,string key){var p=Text(value,key).Split('/');double a,b;return p.Length==2&&double.TryParse(p[0],NumberStyles.Float,CultureInfo.InvariantCulture,out a)&&double.TryParse(p[1],NumberStyles.Float,CultureInfo.InvariantCulture,out b)&&b!=0?a/b:double.TryParse(Text(value,key),NumberStyles.Float,CultureInfo.InvariantCulture,out a)?a:0;}
        public static List<VideoPlan> Plans(JToken stream)
        {
            string pixel=Text(stream,"pix_fmt"),transfer=Text(stream,"color_transfer");
            if(pixel.StartsWith("yuva")||pixel.StartsWith("gbrap")||new[]{"rgba","bgra","argb","abgr","ya8","ya16le"}.Contains(pixel)||stream["tags"]?["alpha_mode"]!=null)return new List<VideoPlan>{new VideoPlan{Codec="copy",Crf=0,Pixel=pixel,Stream=stream}};
            if((stream["side_data_list"]??new JArray()).Any(s=>Text(s,"side_data_type").ToLowerInvariant().Contains("smpte2094")))return new List<VideoPlan>{new VideoPlan{Codec="copy",Crf=0,Pixel=pixel,Hdr=true,Stream=stream}};
            bool dolby=(stream["side_data_list"]??new JArray()).Any(s=>Text(s,"side_data_type").ToLowerInvariant().Contains("dovi"));
            bool hdr=dolby||new[]{"smpte2084","arib-std-b67"}.Contains(transfer)||(stream["side_data_list"]??new JArray()).Any(s=>Text(s,"side_data_type").ToLowerInvariant().Contains("mastering display"));
            int depth; if(!int.TryParse(Text(stream,"bits_per_raw_sample"),out depth))depth=pixel.Contains("10")||pixel.Contains("12")||pixel.Contains("16")&&pixel!="nv16"?10:8;
            bool high=depth>8||pixel.Contains("10")||pixel.Contains("12")||pixel.Contains("16")&&pixel!="nv16"||hdr;
            if(Number(stream,"width")%2!=0||Number(stream,"height")%2!=0)throw new MediaFailure("odd");
            string output=high?"yuv420p10le":Text(stream,"color_range")=="pc"?"yuvj420p":"yuv420p";
            Func<string,int,VideoPlan> make=(codec,crf)=>new VideoPlan{Codec=codec,Crf=crf,Pixel=output,Hdr=hdr,Dolby=dolby,Stream=stream};
            return high?new List<VideoPlan>{make("libx265",23),make("libx265",26)}:new List<VideoPlan>{make("libx264",24),make("libx265",27),make("libx265",24)};
        }
        sealed class Trial{public VideoPlan Plan;public long Bytes;public List<double> Scores=new List<double>(),Lows=new List<double>();}
        public static VideoPlan Choose(string input,JToken stream,int index,double duration,string folder,Func<string,IList<string>,bool,string> run,Action<double> progress,CancellationToken token)
        {
            var candidates=Plans(stream);
            if(duration<=.3||candidates[0].Codec=="copy"||candidates[0].Dolby||new[]{"tt","bb","tb","bt"}.Contains(Text(stream,"field_order")))return candidates[0];
            double length=Math.Min(1,duration);var positions=duration>30?new[]{duration*.1,duration*.5,Math.Min(duration-length,duration*.85)}:duration>5?new[]{duration*.15,Math.Min(duration-length,duration*.7)}:new[]{0.0};
            var references=new List<string>();
            for(int n=0;n<positions.Length;n++){
                token.ThrowIfCancellationRequested();string clip=Path.Combine(folder,"reference-"+index+"-"+n+".nut");
                run("ffmpeg",new[]{"-v","error","-nostdin","-n","-noautorotate","-ss",positions[n].ToString(CultureInfo.InvariantCulture),"-i",input,"-t",length.ToString(CultureInfo.InvariantCulture),"-map","0:v:"+index,"-an","-c:v","ffv1","-level","3","-pix_fmt",candidates[0].Pixel,"-fps_mode","passthrough","-enc_time_base","demux","-f","nut",clip},false);references.Add(clip);
            }
            var trials=new List<Trial>();
            for(int c=0;c<candidates.Count;c++){
                var trial=new Trial{Plan=candidates[c]};
                try{
                    for(int n=0;n<references.Count;n++){
                        token.ThrowIfCancellationRequested();progress((c+(double)n/references.Count)/candidates.Count);string output=Path.Combine(folder,"trial-"+index+"-"+c+"-"+n+".mov");
                        var args=new List<string>{"-v","error","-nostdin","-n","-i",references[n],"-map","0:v:0","-an"};args.AddRange(trial.Plan.Arguments(0));args.AddRange(new[]{"-movflags","+faststart","-f","mov",output});run("ffmpeg",args,false);
                        string data=run("ffmpeg",new[]{"-v","error","-nostdin","-i",references[n],"-i",output,"-filter_complex","[0:v]setpts=PTS-STARTPTS[a];[1:v]setpts=PTS-STARTPTS[b];[a][b]ssim,metadata=mode=print:key=lavfi.ssim.All:file=-","-an","-f","null","-"},true);
                        var values=data.Split('\n').Where(s=>s.StartsWith("lavfi.ssim.All=")).Select(s=>double.Parse(s.Substring("lavfi.ssim.All=".Length),CultureInfo.InvariantCulture)).OrderBy(x=>x).ToList();
                        if(values.Count==0)throw new MediaFailure("quality");trial.Bytes+=new FileInfo(output).Length;trial.Scores.Add(values.Average());trial.Lows.Add(values[Math.Min(values.Count-1,values.Count/10)]);File.Delete(output);
                    }
                    trials.Add(trial);
                }catch{token.ThrowIfCancellationRequested();if(c==0)throw;}
            }
            var reference=trials[0];progress(1);
            return trials.Where(t=>t.Scores.Zip(reference.Scores,(a,b)=>a>=b-.0015).All(v=>v)&&t.Lows.Zip(reference.Lows,(a,b)=>a>=b-.004).All(v=>v)).OrderBy(t=>t.Bytes).First().Plan;
        }
    }
}
