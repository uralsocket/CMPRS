using System;using System.IO;using System.Linq;using System.Threading;using Cmprs;using Newtonsoft.Json;using Newtonsoft.Json.Linq;
static class EngineChecks {
 static int Main(string[] args){var engine=new CompressionEngine(args[0]);var report=new JArray();try{
 foreach(var name in new[]{"normal.mov","vfr.mov","10bit.mov","hevc8.mp4","hevc10.mp4","pq10.mov","hlg10.mov","small.mp4"}){
  var input=Path.Combine(args[1],name);var r=engine.Compress(input,false,CancellationToken.None);
  bool expected=name=="small.mp4"?r.Status=="skipped":r.Status=="ok";if(!expected)throw new Exception(name+": "+r.Status+" "+r.Message);
  if(r.Status=="ok"&&r.OutputBytes>=r.InputBytes)throw new Exception("Larger output saved");
  report.Add(JObject.FromObject(new{name,status=r.Status,bytes=r.OutputBytes,passed=true}));Console.WriteLine("PASS C# "+name);
 }
 using(var c=new CancellationTokenSource()){c.Cancel();var r=engine.Compress(Path.Combine(args[1],"normal.mov"),false,c.Token);if(r.Status!="cancelled")throw new Exception("Cancellation");report.Add(JObject.FromObject(new{name="cancelled",passed=true}));}
 if(Directory.GetFiles(args[1],".CMPRS-*").Any())throw new Exception("Temporary file leftover");return 0;
 }catch(Exception e){Console.Error.WriteLine(e);return 1;}finally{File.WriteAllText(Path.Combine(args[1],"csharp-checks.json"),report.ToString());}}
}
