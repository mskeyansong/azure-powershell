// Writes down everything that Azure.Compute.Batch does with the same input, so that two versions can be compared line by line:
//   surface.txt     every public type and member, with its parameters and default values
//   write.txt       the JSON of every model, with every property set
//   read.txt        what every model makes of the same JSON: complete, empty, with nulls, with numbers as text and the other way round
//   calls.txt       every method of BatchClient: the request, the number of tries, and the result or error for 15 kinds of answers
//   lists.txt       the list methods with a RequestContext, for an object that lacks one of its properties
// Nothing leaves this machine: a handler answers every request. The account, the key and the token are made up.
// The first run (the old SDK) also writes the input for the others: which members exist, and the complete JSON of every model.
using System;
using System.ClientModel.Primitives;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Reflection;
using System.Runtime.ExceptionServices;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Azure;
using Azure.Compute.Batch;
using Azure.Core;
using Azure.Core.Pipeline;

internal static class Program
{
    private const string Url = "https://account.region.batch.azure.com";
    private static readonly BindingFlags Public = BindingFlags.Public | BindingFlags.Instance | BindingFlags.Static | BindingFlags.DeclaredOnly;
    private static readonly Assembly Sdk = typeof(BatchClient).Assembly;
    private static readonly ModelReaderWriterOptions Wire = new ModelReaderWriterOptions("W");
    private static readonly string[] Answers = { "200", "201", "202", "204", "304", "400", "403", "404", "409", "412", "500", "503", "no connection", "not JSON", "only the id" };
    private static string shared;
    private static bool first;
    private static HashSet<string> known;
    private static HashSet<string> knownNames;
    private static bool factoryFirst;

    private static int Main(string[] args)
    {
        CultureInfo.CurrentCulture = CultureInfo.InvariantCulture;
        string output = args[0];
        shared = args[1];
        first = args[2] == "first";
        Directory.CreateDirectory(output);
        Directory.CreateDirectory(shared + "/json");
        Console.WriteLine(Sdk.FullName + " <- " + Sdk.Location);
        Console.WriteLine(typeof(TokenCredential).Assembly.FullName);

        List<string> surface = Surface();
        File.WriteAllLines(output + "/surface.txt", surface);
        if (first)
        {
            File.WriteAllLines(shared + "/members.txt", surface);
        }

        known = new HashSet<string>(File.ReadAllLines(shared + "/members.txt"));
        knownNames = new HashSet<string>(known.Select(line => line.StartsWith("type ", StringComparison.Ordinal) ? "type " + line.Split(' ')[1] : line.Split(" {")[0]));
        Type[] models = Sdk.GetExportedTypes()
            .Where(t => t.IsClass && !t.IsAbstract && t.GetInterfaces().Any(i => i.IsGenericType && i.GetGenericTypeDefinition() == typeof(IPersistableModel<>)))
            .OrderBy(t => t.Name, StringComparer.Ordinal).ToArray();
        File.WriteAllText(output + "/write.txt", WriteModels(models));
        File.WriteAllText(output + "/read.txt", ReadModels(models));
        File.WriteAllText(output + "/calls.txt", Calls());
        File.WriteAllText(output + "/lists.txt", Lists());
        return 0;
    }

    // ---- the public surface

    private static List<string> Surface()
    {
        List<string> lines = new List<string>();
        foreach (Type type in Sdk.GetExportedTypes())
        {
            lines.Add("type " + Name(type) + (type.IsEnum ? " enum" : type.IsValueType ? " struct" : type.IsInterface ? " interface" : " class") + (type.IsSealed ? " sealed" : "") + (type.IsAbstract ? " abstract" : "")
                + " : " + string.Join(", ", new[] { type.BaseType }.Concat(type.GetInterfaces().OrderBy(Name, StringComparer.Ordinal)).Where(t => t != null).Select(Name)));
            foreach (MemberInfo member in type.GetMembers(Public))
            {
                bool accessor = member is MethodInfo { IsSpecialName: true } method && !method.Name.StartsWith("op_", StringComparison.Ordinal);
                if (member is not Type && !accessor)
                {
                    lines.Add(Signature(member));
                }
            }
        }

        lines.Sort(StringComparer.Ordinal);
        return lines;
    }

    private static string Name(Type type)
    {
        if (type.IsGenericType)
        {
            return type.Name.Split('`')[0] + "<" + string.Join(", ", type.GetGenericArguments().Select(Name)) + ">";
        }

        return type.IsArray ? Name(type.GetElementType()) + "[]" : type.IsNested && !type.IsGenericParameter ? Name(type.DeclaringType) + "." + type.Name : type.Name;
    }

    private static string Signature(MemberInfo member)
    {
        string prefix = Name(member.DeclaringType) + "." + member.Name;
        switch (member)
        {
            case MethodBase method:
                string parameters = string.Join(", ", method.GetParameters().Select(p => Name(p.ParameterType) + " " + p.Name + (p.HasDefaultValue ? " = " + (p.DefaultValue ?? "default") : "")));
                return prefix + "(" + parameters + ")" + (method is MethodInfo info ? " : " + Name(info.ReturnType) : "") + (method.IsStatic ? " static" : "") + (method.IsVirtual && !method.IsFinal ? " virtual" : "");
            case PropertyInfo property:
                return prefix + " { " + (property.GetMethod?.IsPublic == true ? "get; " : "") + (property.SetMethod?.IsPublic == true ? "set; " : "") + "} : " + Name(property.PropertyType) + (property.GetMethod?.IsStatic == true ? " static" : "");
            case FieldInfo field:
                return prefix + " : " + Name(field.FieldType) + (field.IsLiteral ? " = " + Convert.ToString(field.GetRawConstantValue(), CultureInfo.InvariantCulture) : "");
            default:
                return prefix;
        }
    }

    // A property that the old SDK also has, whatever its type is now.
    private static bool IsKnown(PropertyInfo property)
    {
        return knownNames.Contains(Name(property.DeclaringType) + "." + property.Name);
    }

    // ---- made-up values, always the same for the same name and type

    private static int Number(string name)
    {
        return name.Aggregate(7, (sum, c) => ((sum * 31) + c) % 9973) + 1;
    }

    private static object Make(Type type, string name, int depth)
    {
        Type inner = Nullable.GetUnderlyingType(type) ?? type;
        if (inner == typeof(string)) { return name + " <\u00fc>&'+\"/%20"; }
        if (inner == typeof(Uri)) { return new Uri("https://example.com/" + name + "/a%20b~c?x=1&y=%7E"); }
        if (inner == typeof(int)) { return Number(name); }
        if (inner == typeof(long)) { return (long)Number(name) * 10000000000L; }
        if (inner == typeof(bool)) { return true; }
        if (inner == typeof(float)) { return Number(name) + 0.5f; }
        if (inner == typeof(double)) { return Number(name) + 0.25d; }
        if (inner == typeof(DateTimeOffset)) { return new DateTimeOffset(2026, 12, 1, 2, 3, 4, TimeSpan.Zero).AddTicks(1234567); }
        if (inner == typeof(TimeSpan)) { return new TimeSpan(1, 2, 3, 4, 500); }
        if (inner == typeof(BinaryData)) { return BinaryData.FromString("{\"a\":1}"); }
        if (inner == typeof(ETag)) { return new ETag("0x8D"); }
        if (inner == typeof(IPAddress)) { return IPAddress.Parse("203.0.113.7"); }
        if (inner == typeof(ResourceIdentifier)) { return new ResourceIdentifier("/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Made/ups/" + name); }
        if (inner == typeof(CancellationToken)) { return CancellationToken.None; }
        if (inner == typeof(RequestContext)) { return new RequestContext(); }
        if (inner == typeof(RequestContent)) { return RequestContent.Create(BinaryData.FromString("{\"made\":\"up\"}")); }
        if (inner == typeof(RequestConditions) || inner == typeof(MatchConditions))
        {
            return new RequestConditions
            {
                IfMatch = new ETag("0x8D0"),
                IfNoneMatch = new ETag("0x8D1"),
                IfModifiedSince = new DateTimeOffset(2026, 12, 1, 0, 0, 0, TimeSpan.Zero),
                IfUnmodifiedSince = new DateTimeOffset(2026, 12, 2, 0, 0, 0, TimeSpan.Zero),
            };
        }

        if (inner == typeof(WaitUntil)) { return WaitUntil.Started; }
        if (inner.IsEnum) { return Enum.GetValues(inner).GetValue(0); }
        if (inner.IsValueType && inner.Assembly == Sdk)
        {
            // A text with known values. Take one of those that the old SDK has.
            PropertyInfo[] values = inner.GetProperties(BindingFlags.Public | BindingFlags.Static).Where(p => p.PropertyType == inner && IsKnown(p)).OrderBy(p => p.Name, StringComparer.Ordinal).ToArray();
            return values[Number(name) % values.Length].GetValue(null);
        }

        if (inner.IsGenericType && inner.GetGenericArguments() is Type[] arguments)
        {
            if (arguments.Length == 2 && arguments[0] == typeof(string))
            {
                IDictionary map = (IDictionary)Activator.CreateInstance(typeof(Dictionary<,>).MakeGenericType(arguments));
                map["key1"] = Make(arguments[1], name + "1", depth + 1);
                map["key2"] = Make(arguments[1], name + "2", depth + 1);
                return map;
            }

            if (arguments.Length == 1 && typeof(IEnumerable).IsAssignableFrom(inner))
            {
                IList list = (IList)Activator.CreateInstance(typeof(List<>).MakeGenericType(arguments));
                list.Add(Make(arguments[0], name + "1", depth + 1));
                list.Add(Make(arguments[0], name + "2", depth + 1));
                return list;
            }
        }

        if (inner.IsClass && inner.Assembly == Sdk && depth < 20)
        {
            return MakeModel(inner, depth);
        }

        throw new NotSupportedException("No value for " + Name(type) + " " + name);
    }

    private static object MakeModel(Type type, int depth)
    {
        ConstructorInfo constructor = type.GetConstructors().Where(c => known.Contains(Signature(c))).OrderBy(c => c.GetParameters().Length).FirstOrDefault();
        MethodInfo factory = constructor == null || factoryFirst ? Factory(type) : null;
        if (constructor == null || factory != null)
        {
            // Only the service makes these. The factory for tests makes them too, also with the values that a customer can't set.
            if (factory == null)
            {
                throw new NotSupportedException("No constructor or factory for " + Name(type));
            }

            return factory.Invoke(null, factory.GetParameters().Select(p => Make(p.ParameterType, p.Name, depth + 1)).ToArray());
        }

        object model = constructor.Invoke(constructor.GetParameters().Select(p => Make(p.ParameterType, p.Name, depth + 1)).ToArray());
        foreach (PropertyInfo property in type.GetProperties(BindingFlags.Public | BindingFlags.Instance).Where(IsKnown).OrderBy(p => p.Name, StringComparer.Ordinal))
        {
            if (property.SetMethod?.IsPublic == true)
            {
                property.SetValue(model, Make(property.PropertyType, property.Name, depth + 1));
            }
            else if (property.PropertyType.IsGenericType && property.GetValue(model) is object value)
            {
                Type[] arguments = property.PropertyType.GetGenericArguments();
                Type collection = typeof(ICollection<>).MakeGenericType(arguments.Length == 1 ? arguments[0] : typeof(KeyValuePair<,>).MakeGenericType(arguments));
                if (collection.IsInstanceOfType(value) && !(bool)collection.GetProperty("IsReadOnly").GetValue(value))
                {
                    collection.GetMethod("Clear").Invoke(value, null);
                    foreach (object item in (IEnumerable)Make(property.PropertyType, property.Name, depth + 1))
                    {
                        collection.GetMethod("Add").Invoke(value, new[] { item });
                    }
                }
            }
        }

        return model;
    }

    private static MethodInfo Factory(Type type)
    {
        return typeof(ComputeBatchModelFactory).GetMethods(Public).Where(m => m.ReturnType == type && IsKnownFactory(m)).OrderByDescending(m => m.GetParameters().Length).FirstOrDefault();
    }

    // The same parameters in the same order. Which of them are optional doesn't matter here.
    private static bool IsKnownFactory(MethodInfo method)
    {
        string plain = Regex.Replace(Signature(method), " = [^,)]+", "");
        return known.Any(line => line.StartsWith("ComputeBatchModelFactory." + method.Name + "(", StringComparison.Ordinal) && Regex.Replace(line, " = [^,)]+", "") == plain);
    }

    // ---- models to JSON, and back

    private static string WriteModels(Type[] models)
    {
        StringBuilder text = new StringBuilder();
        foreach (Type type in models.Where(t => knownNames.Contains("type " + Name(t))))
        {
            text.Append("### ").Append(Name(type)).Append('\n');
            object model = null;
            text.Append(Try(() => { model = MakeModel(type, 0); return "made"; })).Append('\n');
            if (model == null)
            {
                continue;
            }

            text.Append("W ").Append(Try(() => ModelReaderWriter.Write(model, Wire).ToString())).Append('\n');
            string all = Try(() => ModelReaderWriter.Write(model, ModelReaderWriterOptions.Json).ToString());
            text.Append("J ").Append(all).Append('\n');

            // The same with every value that the service can send. That's the JSON to read.
            factoryFirst = true;
            string full = Try(() => ModelReaderWriter.Write(MakeModel(type, 0), ModelReaderWriterOptions.Json).ToString());
            factoryFirst = false;
            text.Append("F ").Append(full).Append('\n');
            if (first)
            {
                File.WriteAllText(shared + "/json/" + type.Name + ".json", full.StartsWith('{') ? full : all.StartsWith('{') ? all : throw new NotSupportedException("No JSON for " + type.Name + ": " + full));
            }
        }

        return text.ToString();
    }

    private static string ReadModels(Type[] models)
    {
        StringBuilder text = new StringBuilder();
        foreach (Type type in models)
        {
            string file = shared + "/json/" + type.Name + ".json";
            if (!File.Exists(file))
            {
                continue;
            }

            string full = File.ReadAllText(file);
            JsonObject json = (JsonObject)JsonNode.Parse(full);
            List<(string Label, string Json)> inputs = new List<(string, string)> { ("complete", full), ("empty", "{}"), ("unknown property", "{\"madeUp\":{\"a\":[1,null]}," + full.Substring(1)) };
            foreach (string property in json.Select(p => p.Key).ToList())
            {
                void Add(string label, JsonNode value)
                {
                    JsonObject changed = (JsonObject)JsonNode.Parse(full);
                    changed[property] = value;
                    inputs.Add((label + " " + property, changed.ToJsonString()));
                }

                Add("null", null);
                if (json[property] is JsonValue value)
                {
                    string raw = value.ToJsonString();
                    if (raw.StartsWith('"'))
                    {
                        Add("empty text", "");
                        if (long.TryParse(value.GetValue<string>(), out long number))
                        {
                            Add("number instead of text", number);
                        }
                    }
                    else if (raw != "true" && raw != "false")
                    {
                        Add("text instead of number", raw);
                    }
                }
            }

            foreach ((string label, string input) in inputs)
            {
                text.Append("### ").Append(Name(type)).Append(", ").Append(label).Append('\n');
                text.Append(Try(() => Dump(ModelReaderWriter.Read(BinaryData.FromString(input), type, Wire), 0))).Append('\n');
            }
        }

        return text.ToString();
    }

    private static string Try(Func<string> action)
    {
        try
        {
            return action();
        }
        catch (Exception ex)
        {
            while (ex is TargetInvocationException && ex.InnerException != null)
            {
                ex = ex.InnerException;
            }

            string more = ex is RequestFailedException failed
                ? " status " + failed.Status + ", code " + failed.ErrorCode + ", data " + string.Join(";", failed.Data.Keys.Cast<object>().Select(k => k + "=" + failed.Data[k]))
                : "";
            string inner = ex.InnerException == null ? "" : "\n  inner " + ex.InnerException.GetType().Name + ": " + ex.InnerException.Message.Replace("\r\n", "\n");
            return "ERROR " + ex.GetType().Name + more + ": " + ex.Message.Replace("\r\n", "\n") + inner;
        }
    }

    // Every public property that the old SDK has too. A new property is only shown if it has a value.
    private static string Dump(object value, int depth)
    {
        string pad = "\n" + new string(' ', (depth + 1) * 2);
        switch (value)
        {
            case null: return "null";
            case string text: return "\"" + text + "\"";
            case BinaryData data: return "binary " + data;
            case DateTimeOffset date: return date.ToString("O", CultureInfo.InvariantCulture);
            case Uri uri: return "uri " + uri.OriginalString;
            case IFormattable formattable: return formattable.ToString(null, CultureInfo.InvariantCulture);
            case bool or IPAddress or ETag or ResourceIdentifier: return value.ToString();
        }

        Type type = value.GetType();
        if (type.IsValueType && !type.IsGenericType)
        {
            return value.ToString();
        }

        if (value is IDictionary map)
        {
            return "{" + string.Concat(map.Keys.Cast<object>().Select(k => pad + k + " = " + Dump(map[k], depth + 1))) + "}";
        }

        if (value is IEnumerable list)
        {
            return "[" + string.Concat(list.Cast<object>().Select(item => pad + Dump(item, depth + 1))) + "]";
        }

        if (depth > 24)
        {
            throw new InvalidOperationException("Too deep");
        }

        StringBuilder result = new StringBuilder(Name(type));
        foreach (PropertyInfo property in type.GetProperties(BindingFlags.Public | BindingFlags.Instance).Where(p => p.GetIndexParameters().Length == 0).OrderBy(p => p.Name, StringComparer.Ordinal))
        {
            bool old = type.Assembly != Sdk || IsKnown(property);
            object part = null;
            string shown = Try(() =>
            {
                part = property.GetValue(value);
                return Dump(part, depth + 1);
            });
            if (old || part != null)
            {
                result.Append(pad).Append(property.Name).Append(old ? " = " : " (new) = ").Append(shown);
            }
        }

        return result.ToString();
    }

    // ---- every method of the client

    private static string Calls()
    {
        StringBuilder text = new StringBuilder();
        MethodInfo[] methods = typeof(BatchClient).GetMethods(Public).Where(m => !m.IsSpecialName && !m.IsStatic && known.Contains(Signature(m))).OrderBy(Signature, StringComparer.Ordinal).ToArray();
        foreach (string sign in new[] { "key", "token" })
        {
            foreach (MethodInfo method in methods)
            {
                foreach (bool everything in new[] { false, true })
                {
                    foreach (string answer in Answers)
                    {
                        text.Append("### ").Append(sign).Append(" | ").Append(Signature(method)).Append(everything ? " | every argument" : " | only required arguments").Append(" | ").Append(answer).Append('\n');
                        Service service = new Service(answer, Returned(method.ReturnType));
                        string result = Try(() => Result(Call(Client(sign, service), method, everything)));
                        text.Append("tries ").Append(service.Log.Count).Append('\n');
                        foreach (string request in service.Log.Distinct())
                        {
                            text.Append(request).Append('\n');
                        }

                        text.Append("=> ").Append(result).Append('\n');
                    }
                }
            }
        }

        return text.ToString();
    }

    private static object Call(BatchClient client, MethodInfo method, bool everything)
    {
        // As a compiled call: an optional argument that isn't given gets its default value.
        object[] arguments = method.GetParameters().Select(p => p.HasDefaultValue && !everything
            ? (p.DefaultValue ?? (p.ParameterType.IsValueType ? Activator.CreateInstance(p.ParameterType) : null))
            : Make(p.ParameterType, p.Name, 0)).ToArray();
        if (method.Name.Contains("File", StringComparison.Ordinal))
        {
            // For files, the SDK only accepts the two conditions with a date.
            foreach (RequestConditions conditions in arguments.OfType<RequestConditions>())
            {
                conditions.IfMatch = null;
                conditions.IfNoneMatch = null;
            }
        }

        try
        {
            return method.Invoke(client, arguments);
        }
        catch (TargetInvocationException ex)
        {
            ExceptionDispatchInfo.Capture(ex.InnerException).Throw();
            throw;
        }
    }

    private static string Lists()
    {
        StringBuilder text = new StringBuilder();
        foreach ((string name, string model) in new[] { ("GetPools", "BatchPool"), ("GetJobs", "BatchJob"), ("GetJobsFromSchedule", "BatchJob"), ("GetJobSchedules", "BatchJobSchedule"), ("GetTasks", "BatchTask"), ("GetNodes", "BatchNode") })
        {
            MethodInfo method = typeof(BatchClient).GetMethods(Public).Single(m => m.Name == name && m.ReturnType == typeof(Pageable<BinaryData>) && known.Contains(Signature(m)));
            string full = File.ReadAllText(shared + "/json/" + model + ".json");
            List<(string Label, string Json)> inputs = new List<(string, string)> { ("complete", full), ("empty", "{}") };
            foreach (string property in ((JsonObject)JsonNode.Parse(full)).Select(p => p.Key).ToList())
            {
                JsonObject less = (JsonObject)JsonNode.Parse(full);
                less.Remove(property);
                inputs.Add(("without " + property, less.ToJsonString()));
            }

            foreach ((string label, string json) in inputs)
            {
                Service service = new Service("200", method.ReturnType) { Item = json };
                text.Append("### ").Append(name).Append(", ").Append(label).Append("\n=> ").Append(Try(() => Result(Call(Client("token", service), method, false)))).Append('\n');
            }
        }

        return text.ToString();
    }

    private static BatchClient Client(string sign, Service service)
    {
        BatchClientOptions options = new BatchClientOptions(BatchClientOptions.ServiceVersion.V2025_06_01) { Transport = new HttpClientTransport(new HttpClient(service)) };
        options.Retry.MaxRetries = 2;
        options.Retry.Delay = TimeSpan.Zero;
        options.Retry.MaxDelay = TimeSpan.Zero;
        options.Retry.Mode = RetryMode.Fixed;
        return sign == "key"
            ? new BatchClient(new Uri(Url), new AzureNamedKeyCredential("account", Convert.ToBase64String(Encoding.ASCII.GetBytes("test-only"))), options)
            : new BatchClient(new Uri(Url), new FakeToken(), options);
    }

    private static Type Returned(Type type)
    {
        while (type.IsGenericType && (type.GetGenericTypeDefinition() == typeof(Task<>) || type.GetGenericTypeDefinition() == typeof(ValueTask<>)))
        {
            type = type.GetGenericArguments()[0];
        }

        return type;
    }

    private static string Result(object returned)
    {
        if (returned is Task task)
        {
            task.GetAwaiter().GetResult();
            returned = task.GetType().GetProperty("Result")?.GetValue(task);
        }

        if (returned == null)
        {
            return "nothing";
        }

        Type type = returned.GetType();
        for (Type t = type; t != null; t = t.BaseType)
        {
            if (!t.IsGenericType)
            {
                continue;
            }

            Type definition = t.GetGenericTypeDefinition();
            if (definition == typeof(Pageable<>))
            {
                return Pages(((IEnumerable)t.GetMethod("AsPages").Invoke(returned, new object[] { null, null })).Cast<object>().ToList());
            }

            if (definition == typeof(AsyncPageable<>))
            {
                return (string)typeof(Program).GetMethod(nameof(PagesAsync), BindingFlags.NonPublic | BindingFlags.Static).MakeGenericMethod(t.GetGenericArguments()).Invoke(null, new[] { returned });
            }

            if (definition == typeof(Response<>))
            {
                Response raw = (Response)t.GetMethod("GetRawResponse").Invoke(returned, null);
                return "Response " + raw.Status + " " + Dump(t.GetProperty("Value").GetValue(returned), 0);
            }
        }

        switch (returned)
        {
            case Response response:
                return "Response " + response.Status + (response.IsError ? " error " : " ") + response.Content;
            case Operation operation:
                return type.Name + ", id " + operation.Id + ", completed " + operation.HasCompleted + ", " + operation.GetRawResponse().Status;
            default:
                return Dump(returned, 0);
        }
    }

    private static string Pages(List<object> pages)
    {
        return string.Concat(pages.Select((page, i) =>
        {
            Type t = page.GetType();
            while (!(t.IsGenericType && t.GetGenericTypeDefinition() == typeof(Page<>)))
            {
                t = t.BaseType;
            }

            // The token has a line of its own, because it's a known difference.
            return "\npage " + (i + 1) + " " + Dump(t.GetProperty("Values").GetValue(page), 1) + "\npage token " + (t.GetProperty("ContinuationToken").GetValue(page) ?? "none");
        }));
    }

    private static string PagesAsync<T>(AsyncPageable<T> items)
    {
        async Task<List<object>> Read()
        {
            List<object> pages = new List<object>();
            await foreach (Page<T> page in items.AsPages())
            {
                pages.Add(page);
            }

            return pages;
        }

        return Pages(Read().GetAwaiter().GetResult());
    }

    private sealed class FakeToken : TokenCredential
    {
        public override AccessToken GetToken(TokenRequestContext context, CancellationToken cancellationToken)
        {
            return new AccessToken("scopes=" + string.Join(",", context.Scopes), DateTimeOffset.UtcNow.AddHours(1));
        }

        public override ValueTask<AccessToken> GetTokenAsync(TokenRequestContext context, CancellationToken cancellationToken)
        {
            return new ValueTask<AccessToken>(this.GetToken(context, cancellationToken));
        }
    }

    // Answers every request of one call, and keeps what was sent.
    private sealed class Service : HttpMessageHandler
    {
        private readonly string answer;
        private readonly Type expected;

        internal Service(string answer, Type expected)
        {
            this.answer = answer;
            this.expected = expected;
        }

        internal List<string> Log { get; } = new List<string>();

        internal string Item { get; set; }

        protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            return this.Answer(request);
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            return Task.FromResult(this.Answer(request));
        }

        private HttpResponseMessage Answer(HttpRequestMessage request)
        {
            StringBuilder log = new StringBuilder(request.Method + " " + request.RequestUri.AbsoluteUri);
            foreach (KeyValuePair<string, IEnumerable<string>> header in request.Headers.OrderBy(h => h.Key, StringComparer.OrdinalIgnoreCase))
            {
                string value = string.Join(", ", header.Value);
                value = header.Key.ToLowerInvariant() switch
                {
                    "client-request-id" or "x-ms-client-request-id" => "(id)",
                    "ocp-date" => value.StartsWith("Tue, 01 Dec 2026", StringComparison.Ordinal) ? value : "(now)",
                    "authorization" => value.StartsWith("SharedKey ", StringComparison.Ordinal) ? "SharedKey (signature)" : value,
                    "user-agent" => Regex.Replace(value, "Batch/[^ ]+", "Batch/(version)"),
                    _ => value,
                };
                log.Append("\n  ").Append(header.Key).Append(": ").Append(value);
            }

            if (request.Content == null)
            {
                log.Append("\n  no body");
            }
            else
            {
                string body = new StreamReader(request.Content.ReadAsStream()).ReadToEnd();
                log.Append("\n  body with length ").Append(request.Content.Headers.ContentLength).Append(", type ").Append(request.Content.Headers.ContentType?.ToString() ?? "none").Append(": ").Append(body);
            }

            this.Log.Add(log.ToString());
            if (this.answer == "no connection")
            {
                throw new HttpRequestException("Made up: no connection");
            }

            int status = int.TryParse(this.answer, out int number) ? number : 200;
            string type = "application/json; odata=minimalmetadata";
            string content = "";
            if (this.answer == "not JSON")
            {
                content = "<html>made up</html>";
                type = "text/html";
            }
            else if (status >= 400)
            {
                content = "{\"odata.metadata\":\"" + Url + "/$metadata#errors/@Element\",\"code\":\"MadeUp" + status
                    + "\",\"message\":{\"lang\":\"en-US\",\"value\":\"Made up by the test.\\nRequestId:1\\nTime:2026\"},\"values\":[{\"key\":\"Reason\",\"value\":\"Test.\"}]}";
            }
            else if (status < 204)
            {
                content = this.Body(request);
            }

            bool head = request.Method == HttpMethod.Head;
            HttpResponseMessage response = new HttpResponseMessage((HttpStatusCode)status) { RequestMessage = request, Content = new ByteArrayContent(Encoding.UTF8.GetBytes(head ? "" : content)) };
            response.Headers.TryAddWithoutValidation("request-id", "00000000-0000-0000-0000-000000000123");
            response.Headers.TryAddWithoutValidation("DataServiceVersion", "3.0");
            response.Content.Headers.TryAddWithoutValidation("Content-Type", type);
            if (head)
            {
                response.Headers.TryAddWithoutValidation("ocp-creation-time", "Mon, 30 Nov 2026 07:00:00 GMT");
                response.Headers.TryAddWithoutValidation("ocp-batch-file-isdirectory", "False");
                response.Headers.TryAddWithoutValidation("ocp-batch-file-mode", "0100644");
                response.Headers.TryAddWithoutValidation("ocp-batch-file-url", "https%3A%2F%2Fexample.com%2Fjobs%2Fjob1");
                response.Content.Headers.TryAddWithoutValidation("Last-Modified", "Mon, 30 Nov 2026 08:00:00 GMT");
                response.Content.Headers.ContentLength = 20;
            }

            return response;
        }

        private string Body(HttpRequestMessage request)
        {
            if (!this.expected.IsGenericType)
            {
                return this.expected == typeof(Response) ? "{\"made\":\"up\"}" : "";
            }

            string file = shared + "/json/" + this.expected.GetGenericArguments()[0].Name + ".json";
            string json = this.Item ?? (this.answer == "only the id" ? "{\"id\":\"only\"}" : File.Exists(file) ? File.ReadAllText(file) : "{\"made\":\"up\"}");
            if (!this.expected.Name.Contains("Pageable", StringComparison.Ordinal))
            {
                return json;
            }

            // Two pages. The link has another API version, and characters that need escaping.
            return this.Log.Count == 1
                ? "{\"value\":[" + json + "],\"odata.nextLink\":\"" + Url + request.RequestUri.AbsolutePath + "?$skiptoken=a%2Bb%2Fc%26d%3D%3D&api-version=2020-01-01\"}"
                : "{\"value\":[" + json + "]}";
        }
    }
}
