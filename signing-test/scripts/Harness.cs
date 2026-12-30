using Azure;
using Azure.Compute.Batch;
using Azure.Core;
using Azure.Core.Pipeline;
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace SigningTest
{
    /// <summary>One request, with the Az.Batch command that will send it.</summary>
    public sealed class Call
    {
        private readonly Func<BatchClient, Response> send;

        public Call(string name, Func<BatchClient, Response> send)
        {
            this.Name = name;
            this.send = send;
        }

        public string Name { get; }

        public int Send(BatchClient client)
        {
            return this.send(client).Status;
        }
    }

    public static class Harness
    {
        // Characters that need escaping, in both file requests.
        private const string FileName = "wd/out put (1)+#%25 \u00fc.txt";

        /// <summary>The transport of the last client. BatchClient sends with the one in its options.</summary>
        public static string Transport { get; private set; }

        /// <summary>
        /// A client as Azure PowerShell would make it: its retries, API version 2025-06-01, and a policy that changes the user
        /// agent on every attempt. Nothing in it touches the body or the signature.
        /// </summary>
        public static BatchClient Create(string url, string account, string key, string variant, string token)
        {
            BatchClientOptions options = new BatchClientOptions(BatchClientOptions.ServiceVersion.V2025_06_01);
            Transport = options.Transport.GetType().FullName;
            options.Retry.Mode = RetryMode.Exponential;
            options.Retry.Delay = TimeSpan.FromSeconds(1);
            options.Retry.MaxRetries = 6;
            options.Retry.NetworkTimeout = TimeSpan.FromMinutes(1);
            options.AddPolicy(new UserAgent(), HttpPipelinePosition.PerRetry);
            if (variant != "sdk")
            {
                throw new ArgumentException(variant);
            }

            if (token == null)
            {
                return new BatchClient(new Uri(url), new AzureNamedKeyCredential(account, key), options);
            }

            // Azure.Core only sends a token to an https address. This last policy turns the address back into http, so that the
            // listener can read the request. Everything before it sees a normal token request.
            options.AddPolicy(new BackToHttp(), HttpPipelinePosition.BeforeTransport);
            return new BatchClient(new Uri(url.Replace("http://", "https://")), new FakeToken(token), options);
        }

        public static Call[] KeyCalls()
        {
            RequestConditions conditions = new RequestConditions
            {
                IfMatch = new ETag("0x8D0"),
                IfNoneMatch = new ETag("0x8D1"),
                IfModifiedSince = new DateTimeOffset(2026, 12, 1, 0, 0, 0, TimeSpan.Zero),
                IfUnmodifiedSince = new DateTimeOffset(2026, 12, 2, 0, 0, 0, TimeSpan.Zero),
            };
            TimeSpan timeout = TimeSpan.FromSeconds(20);
            return new[]
            {
                // The 7 DELETE operations (6 commands).
                new Call("DeletePool", c => c.DeletePool(WaitUntil.Started, "pool1").GetRawResponse()),
                new Call("DeleteNodeUser", c => c.DeleteNodeUser("pool1", "node1", "user1")),
                new Call("DeleteJob", c => c.DeleteJob(WaitUntil.Started, "job1").GetRawResponse()),
                new Call("DeleteJobSchedule", c => c.DeleteJobSchedule(WaitUntil.Started, "schedule1").GetRawResponse()),
                new Call("DeleteTask", c => c.DeleteTask("job1", "task1")),
                new Call("DeleteTaskFile (escaped name, two options)", c => c.DeleteTaskFile("job1", "task1", FileName, timeout, null, true)),
                new Call("DeleteNodeFile (escaped name, one option)", c => c.DeleteNodeFile("pool1", "node1", FileName, null, null, true)),

                // The 13 POSTs without a body (13 commands).
                new Call("DisablePoolAutoScale", c => c.DisablePoolAutoScale("pool1")),
                new Call("StopPoolResize", c => c.StopPoolResize(WaitUntil.Started, "pool1").GetRawResponse()),
                new Call("EnableNodeScheduling", c => c.EnableNodeScheduling("pool1", "node1")),
                new Call("DisableNodeScheduling", c => c.DisableNodeScheduling("pool1", "node1", (BatchNodeDisableSchedulingOptions)null)),
                new Call("RebootNode", c => c.RebootNode(WaitUntil.Started, "pool1", "node1").GetRawResponse()),
                new Call("ReimageNode", c => c.ReimageNode(WaitUntil.Started, "pool1", "node1").GetRawResponse()),
                new Call("EnableJob", c => c.EnableJob(WaitUntil.Started, "job1").GetRawResponse()),
                new Call("TerminateJob", c => c.TerminateJob(WaitUntil.Started, "job1").GetRawResponse()),
                new Call("EnableJobSchedule", c => c.EnableJobSchedule("schedule1")),
                new Call("DisableJobSchedule", c => c.DisableJobSchedule("schedule1")),
                new Call("TerminateJobSchedule", c => c.TerminateJobSchedule(WaitUntil.Started, "schedule1").GetRawResponse()),
                new Call("ReactivateTask", c => c.ReactivateTask("job1", "task1")),
                new Call("TerminateTask", c => c.TerminateTask("job1", "task1")),

                // Controls that the SDK signs correctly today.
                new Call("GetPool", c => c.GetPool("pool1").GetRawResponse()),
                new Call("EnablePoolAutoScale (with a body)", c => c.EnablePoolAutoScale("pool1", new BatchPoolEnableAutoScaleOptions { AutoScaleFormula = "$TargetDedicated=0;" })),

                // More signed parts than our commands use: all four conditions.
                new Call("DeletePool (conditions)", c => c.DeletePool(WaitUntil.Started, "conditions1", null, null, conditions).GetRawResponse()),
                new Call("StopPoolResize (conditions)", c => c.StopPoolResize(WaitUntil.Started, "conditions1", null, null, conditions).GetRawResponse()),

                // Every header that Batch's rules name, which none of our requests without a body has.
                new Call("DeleteTask (every header)", c => c.DeleteTask("headers1", "task1", null, null, conditions, EveryHeader())),
                new Call("TerminateTask (every header)", c => c.TerminateTask("headers1", "task1", null, null, conditions, EveryHeader())),

                // The listener answers these with 503 first, then 200.
                new Call("DeleteTask (503, then 200)", c => c.DeleteTask("retry1", "task1")),
                new Call("DisablePoolAutoScale (503, then 200)", c => c.DisablePoolAutoScale("retry1")),
            };
        }

        public static Call[] TokenCalls()
        {
            return new[] { new Call("DeletePool (fake Entra token)", c => c.DeletePool(WaitUntil.Started, "token1").GetRawResponse()) };
        }

        private static RequestContext EveryHeader()
        {
            RequestContext context = new RequestContext();
            context.AddPolicy(new ExtraHeaders(), HttpPipelinePosition.PerCall);
            return context;
        }

        private sealed class ExtraHeaders : HttpPipelineSynchronousPolicy
        {
            public override void OnSendingRequest(HttpMessage message)
            {
                RequestHeaders headers = message.Request.Headers;
                headers.SetValue("Content-Encoding", "identity");
                headers.SetValue("Content-Language", "en-US");
                headers.SetValue("Content-MD5", "1B2M2Y8AsgTpgAmY7PhCfg==");
                headers.SetValue("Content-Type", "application/json; odata=minimalmetadata");
                headers.SetValue("Range", "bytes=0-9");
                headers.SetValue("OCP-Test", "made up");
                headers.SetValue("ocp-range", "bytes=0-9");
                headers.SetValue("ocp-a", "sorts before ocp-date");
            }
        }

        private sealed class UserAgent : HttpPipelineSynchronousPolicy
        {
            public override void OnSendingRequest(HttpMessage message)
            {
                // In Azure.Core 1.64.0 and 1.65.1 each transport creates its own nested request type.
                if (message.Request.GetType().DeclaringType?.FullName != Transport)
                {
                    throw new InvalidOperationException("Unexpected request transport: " + message.Request.GetType().FullName);
                }
                string current = message.Request.Headers.TryGetValue("User-Agent", out string value) ? value : string.Empty;
                if (!current.StartsWith("AzurePowershell/", StringComparison.Ordinal))
                {
                    message.Request.Headers.SetValue("User-Agent", "AzurePowershell/test " + current);
                }
            }
        }

        private sealed class BackToHttp : HttpPipelineSynchronousPolicy
        {
            public override void OnSendingRequest(HttpMessage message)
            {
                message.Request.Uri.Scheme = "http";
            }
        }

        private sealed class FakeToken : TokenCredential
        {
            private readonly string token;

            public FakeToken(string token)
            {
                this.token = token;
            }

            public override AccessToken GetToken(TokenRequestContext requestContext, CancellationToken cancellationToken)
            {
                return new AccessToken(this.token, DateTimeOffset.UtcNow.AddHours(1));
            }

            public override ValueTask<AccessToken> GetTokenAsync(TokenRequestContext requestContext, CancellationToken cancellationToken)
            {
                return new ValueTask<AccessToken>(GetToken(requestContext, cancellationToken));
            }
        }
    }
}
