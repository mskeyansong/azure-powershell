# Dot-sourced by the driver. A raw TCP listener on 127.0.0.1 that keeps the exact request bytes and gives the answers of
# requests.csv: "503 200" means 503 the first time and 200 after that. It runs in the driver, not in the test process, so it
# can't influence what the SDK sends. A 503 asks for a wait of 2 s. By itself Azure.Core waits 0.8 to 1.2 s, and then both
# attempts could have the same date, which only has seconds. From recorder.ps1 of the first test.
if (-not ('OfflineSigning.Recorder' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
namespace OfflineSigning {
    public sealed class Recorder : IDisposable {
        sealed class Rule { public string Method; public Regex Path; public string[] Answers; public int Used; }
        readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        readonly List<byte[]> requests = new List<byte[]>();
        readonly List<string> notes = new List<string>();
        readonly List<Rule> rules = new List<Rule>();
        volatile bool stop;
        public int Port { get; private set; }
        public Recorder(string[] methods, string[] paths, string[] answers) {
            for (int i = 0; i < methods.Length; i++) rules.Add(new Rule { Method = methods[i], Path = new Regex(paths[i]), Answers = answers[i].Split(' ') });
            listener.Start();
            Port = ((IPEndPoint)listener.LocalEndpoint).Port;
            new Thread(Loop) { IsBackground = true }.Start();
        }
        public byte[][] Requests { get { lock (requests) return requests.ToArray(); } }
        // For each request: when it arrived (UTC) and what it was answered.
        public string[] Notes { get { lock (requests) return notes.ToArray(); } }
        void Loop() {
            while (!stop) {
                TcpClient c;
                try { c = listener.AcceptTcpClient(); } catch { return; }
                try { using (c) Serve(c.GetStream()); } catch (IOException) { }
            }
        }
        static int HeaderEnd(List<byte> b) {
            for (int i = 3; i < b.Count; i++) if (b[i - 3] == 13 && b[i - 2] == 10 && b[i - 1] == 13 && b[i] == 10) return i + 1;
            return -1;
        }
        string Answer(string method, string path) {
            foreach (var r in rules) if (r.Method == method && r.Path.IsMatch(path)) return r.Answers[Math.Min(r.Used++, r.Answers.Length - 1)];
            return "404";
        }
        void Serve(NetworkStream s) {
            var all = new List<byte>(); var buf = new byte[8192]; int end;
            s.ReadTimeout = 10000;
            while ((end = HeaderEnd(all)) < 0) { int n = s.Read(buf, 0, buf.Length); if (n <= 0) return; for (int i = 0; i < n; i++) all.Add(buf[i]); }
            var at = DateTime.UtcNow;
            string head = Encoding.ASCII.GetString(all.ToArray(), 0, end);
            long length = 0;
            foreach (var line in head.Split('\n')) if (line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase)) length = long.Parse(line.Substring(15).Trim());
            if (head.IndexOf("Expect: 100-continue", StringComparison.OrdinalIgnoreCase) >= 0) { var go = Encoding.ASCII.GetBytes("HTTP/1.1 100 Continue\r\n\r\n"); s.Write(go, 0, go.Length); }
            while (all.Count < end + length) { int n = s.Read(buf, 0, buf.Length); if (n <= 0) break; for (int i = 0; i < n; i++) all.Add(buf[i]); }
            // Anything the client sends beyond what it announced (a chunked body, stray bytes) would arrive now.
            Thread.Sleep(150);
            while (s.DataAvailable) { int n = s.Read(buf, 0, buf.Length); if (n <= 0) break; for (int i = 0; i < n; i++) all.Add(buf[i]); }
            string method = head.Split(' ')[0], path = head.Split(' ')[1].Split('?')[0];
            string status = Answer(method, path), body = "";
            if (status == "503") body = "{\"code\":\"ServerBusy\",\"message\":{\"lang\":\"en-US\",\"value\":\"Made up by the test.\"}}";
            else if (status == "404") body = "{\"code\":\"NotExpected\",\"message\":{\"lang\":\"en-US\",\"value\":\"No answer for this request in requests.csv.\"}}";
            else if (method == "GET") body = "{\"id\":\"pool1\",\"state\":\"active\",\"vmSize\":\"standard_d2s_v3\"}";
            lock (requests) { requests.Add(all.ToArray()); notes.Add(at.ToString("HH:mm:ss.fff") + " answered " + status); }
            string reason = status == "200" ? "OK" : status == "202" ? "Accepted" : status == "204" ? "No Content" : status == "503" ? "Service Unavailable" : "Not Found";
            var reply = Encoding.ASCII.GetBytes("HTTP/1.1 " + status + " " + reason + "\r\n" + (body.Length > 0 ? "Content-Type: application/json;odata=minimalmetadata\r\n" : "") +
                (status == "503" ? "Retry-After: 2\r\n" : "") + (status == "204" ? "" : "Content-Length: " + body.Length + "\r\n") + "request-id: 00000000-0000-0000-0000-000000000000\r\nDataServiceVersion: 3.0\r\nConnection: close\r\n\r\n" + body);
            s.Write(reply, 0, reply.Length); s.Flush();
        }
        public void Dispose() { stop = true; listener.Stop(); }
    }
}
'@
}
