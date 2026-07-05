using System.Globalization;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using AddressCleansing.Functions.Models;
using Azure.Core;
using Azure.Security.KeyVault.Secrets;
using Azure.Storage.Blobs;
using Azure.Storage.Blobs.Models;
using CsvHelper;
using Microsoft.Extensions.Logging;

namespace AddressCleansing.Functions.Services;

public sealed class AddressCleansingService
{
    private static readonly string[] RequiredFields =
    [
        "RecordID",
        "AddressLine1",
        "Locality",
        "AdministrativeArea",
        "PostalCode",
        "Country"
    ];

    private static readonly string[] CleansedColumns =
    [
        "MelissaResults",
        "FormattedAddress",
        "CleansedAddressLine1",
        "CleansedAddressLine2",
        "CleansedLocality",
        "CleansedAdministrativeArea",
        "CleansedPostalCode",
        "CountryName",
        "CountryISO2",
        "CountryISO3",
        "Latitude",
        "Longitude",
        "MelissaAddressKey",
        "DeliveryIndicator",
        "ApiHttpStatus",
        "ProcessedUtc"
    ];

    private static readonly string[] RejectedColumns =
    [
        "RejectionReason",
        "ApiHttpStatus",
        "MelissaResults"
    ];

    private readonly BlobServiceClient _blobServiceClient;
    private readonly SecretClient _secretClient;
    private readonly HttpClient _httpClient;
    private readonly ILogger<AddressCleansingService> _logger;
    private readonly string _melissaSecretName;
    private readonly string _melissaApiUrl;
    private readonly string _melissaOptions;

    public AddressCleansingService(
        TokenCredential credential,
        HttpClient httpClient,
        ILogger<AddressCleansingService> logger)
    {
        _httpClient = httpClient;
        _logger = logger;

        var storageAccountUrl = RequiredSetting("STORAGE_ACCOUNT_URL");
        var keyVaultUrl = RequiredSetting("KEY_VAULT_URL");
        _melissaSecretName = RequiredSetting("MELISSA_SECRET_NAME");
        _melissaApiUrl = RequiredSetting("MELISSA_API_URL");
        _melissaOptions = Environment.GetEnvironmentVariable("MELISSA_OPTIONS") ?? string.Empty;

        _blobServiceClient = new BlobServiceClient(new Uri(storageAccountUrl), credential);
        _secretClient = new SecretClient(new Uri(keyVaultUrl), credential);
    }

    public async Task<ProcessSummary> ProcessAsync(
        CleanseRequest request,
        CancellationToken cancellationToken)
    {
        var started = DateTimeOffset.UtcNow;
        var timestamp = started.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        var container = _blobServiceClient.GetBlobContainerClient(request.Container);
        var inputBlob = container.GetBlobClient(request.InputBlob);

        if (!(await inputBlob.ExistsAsync(cancellationToken)).Value)
        {
            throw new FileNotFoundException($"Input blob was not found: {request.Container}/{request.InputBlob}");
        }

        var download = await inputBlob.DownloadContentAsync(cancellationToken);
        var sourceBytes = download.Value.Content.ToArray();
        var sourceText = Encoding.UTF8.GetString(sourceBytes);
        var inputRows = ReadCsv(sourceText, out var inputColumns);

        var validRecords = new List<PendingRecord>();
        var rejectedRows = new List<Dictionary<string, string>>();

        foreach (var row in inputRows)
        {
            var missing = RequiredFields
                .Where(field => !row.TryGetValue(field, out var value) || string.IsNullOrWhiteSpace(value))
                .ToArray();

            if (missing.Length > 0)
            {
                var rejected = Copy(row);
                rejected["RejectionReason"] = "Missing required field(s): " + string.Join(", ", missing);
                rejected["ApiHttpStatus"] = string.Empty;
                rejected["MelissaResults"] = string.Empty;
                rejectedRows.Add(rejected);
                continue;
            }

            validRecords.Add(new PendingRecord(row, CreateMelissaRequest(row)));
        }

        var licenseKey = (await _secretClient.GetSecretAsync(
            _melissaSecretName,
            cancellationToken: cancellationToken)).Value.Value;

        var cleansedRows = new List<Dictionary<string, string>>();
        var transmissionReference = $"ADF-CS10-{started:yyyyMMdd'T'HHmmss'Z'}";

        foreach (var batch in validRecords.Chunk(100))
        {
            await ProcessBatchAsync(
                batch,
                licenseKey,
                transmissionReference,
                cleansedRows,
                rejectedRows,
                started,
                cancellationToken);
        }

        var baseName = Path.GetFileNameWithoutExtension(request.InputBlob);
        var extension = Path.GetExtension(request.InputBlob);
        var curatedPath = $"curated/output/{baseName}-cleansed-{timestamp}.csv";
        var rejectedPath = $"rejected/error/{baseName}-rejected-{timestamp}.csv";
        string? archivePath = null;

        await UploadCsvAsync(
            container.GetBlobClient(curatedPath),
            cleansedRows,
            CombineColumns(inputColumns, CleansedColumns),
            cancellationToken);

        await UploadCsvAsync(
            container.GetBlobClient(rejectedPath),
            rejectedRows,
            CombineColumns(inputColumns, RejectedColumns),
            cancellationToken);

        if (request.ArchiveInput)
        {
            archivePath = $"landing/archive/{baseName}-{timestamp}{extension}";
            var archiveBlob = container.GetBlobClient(archivePath);
            await archiveBlob.UploadAsync(
                BinaryData.FromBytes(sourceBytes),
                overwrite: true,
                cancellationToken: cancellationToken);
            await archiveBlob.SetHttpHeadersAsync(
                new BlobHttpHeaders { ContentType = "text/csv; charset=utf-8" },
                cancellationToken: cancellationToken);
            await inputBlob.DeleteIfExistsAsync(
                DeleteSnapshotsOption.IncludeSnapshots,
                cancellationToken: cancellationToken);
        }

        _logger.LogInformation(
            "Processed {InputCount} rows: {CleansedCount} cleansed and {RejectedCount} rejected.",
            inputRows.Count,
            cleansedRows.Count,
            rejectedRows.Count);

        return new ProcessSummary(
            "Succeeded",
            request.InputBlob,
            curatedPath,
            rejectedPath,
            archivePath,
            inputRows.Count,
            cleansedRows.Count,
            rejectedRows.Count,
            DateTimeOffset.UtcNow);
    }

    private async Task ProcessBatchAsync(
        PendingRecord[] batch,
        string licenseKey,
        string transmissionReference,
        List<Dictionary<string, string>> cleansedRows,
        List<Dictionary<string, string>> rejectedRows,
        DateTimeOffset started,
        CancellationToken cancellationToken)
    {
        var payload = new
        {
            CustomerID = licenseKey,
            Options = _melissaOptions,
            Records = batch.Select(item => item.MelissaRequest).ToArray(),
            TransmissionReference = transmissionReference
        };

        using var request = new HttpRequestMessage(HttpMethod.Post, _melissaApiUrl)
        {
            Content = JsonContent.Create(payload)
        };
        request.Headers.Accept.ParseAdd("application/json");

        using var response = await _httpClient
            .SendAsync(request, cancellationToken);

        var responseBody = await response.Content.ReadAsStringAsync(cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            foreach (var item in batch)
            {
                AddRejected(
                    rejectedRows,
                    item.Input,
                    $"Melissa API returned HTTP {(int)response.StatusCode}.",
                    ((int)response.StatusCode).ToString(CultureInfo.InvariantCulture),
                    string.Empty);
            }
            return;
        }

        using var document = JsonDocument.Parse(responseBody);
        var root = document.RootElement;
        var transmissionResults = GetString(root, "TransmissionResults");
        var recordsById = new Dictionary<string, JsonElement>(StringComparer.Ordinal);

        if (root.TryGetProperty("Records", out var records) && records.ValueKind == JsonValueKind.Array)
        {
            foreach (var record in records.EnumerateArray())
            {
                var recordId = GetString(record, "RecordID");
                if (!string.IsNullOrEmpty(recordId))
                {
                    recordsById[recordId] = record.Clone();
                }
            }
        }

        foreach (var item in batch)
        {
            var recordId = item.MelissaRequest["RecordID"];
            if (!recordsById.TryGetValue(recordId, out var result))
            {
                var reason = "Melissa response did not contain the submitted RecordID.";
                if (!string.IsNullOrWhiteSpace(transmissionResults))
                {
                    reason += $" TransmissionResults: {transmissionResults}";
                }

                AddRejected(
                    rejectedRows,
                    item.Input,
                    reason,
                    ((int)response.StatusCode).ToString(CultureInfo.InvariantCulture),
                    string.Empty);
                continue;
            }

            var output = Copy(item.Input);
            output["MelissaResults"] = GetString(result, "Results");
            output["FormattedAddress"] = GetString(result, "FormattedAddress");
            output["CleansedAddressLine1"] = GetString(result, "AddressLine1");
            output["CleansedAddressLine2"] = GetString(result, "AddressLine2");
            output["CleansedLocality"] = GetString(result, "Locality");
            output["CleansedAdministrativeArea"] = GetString(result, "AdministrativeArea");
            output["CleansedPostalCode"] = GetString(result, "PostalCode");
            output["CountryName"] = GetString(result, "CountryName");
            output["CountryISO2"] = GetString(result, "CountryISO3166_1_Alpha2");
            output["CountryISO3"] = GetString(result, "CountryISO3166_1_Alpha3");
            output["Latitude"] = GetString(result, "Latitude");
            output["Longitude"] = GetString(result, "Longitude");
            output["MelissaAddressKey"] = GetString(result, "MelissaAddressKey");
            output["DeliveryIndicator"] = GetString(result, "DeliveryIndicator");
            output["ApiHttpStatus"] = ((int)response.StatusCode).ToString(CultureInfo.InvariantCulture);
            output["ProcessedUtc"] = started.ToString("O", CultureInfo.InvariantCulture);
            cleansedRows.Add(output);
        }
    }

    private static List<Dictionary<string, string>> ReadCsv(
        string csvText,
        out List<string> headers)
    {
        using var reader = new StringReader(csvText);
        using var csv = new CsvReader(reader, CultureInfo.InvariantCulture);

        headers = [];
        var rows = new List<Dictionary<string, string>>();
        if (!csv.Read())
        {
            return rows;
        }

        csv.ReadHeader();
        headers = csv.HeaderRecord?.ToList() ?? [];

        while (csv.Read())
        {
            var row = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var header in headers)
            {
                row[header] = csv.GetField(header) ?? string.Empty;
            }
            rows.Add(row);
        }

        return rows;
    }

    private static async Task UploadCsvAsync(
        BlobClient blob,
        IReadOnlyCollection<Dictionary<string, string>> rows,
        IReadOnlyList<string> columns,
        CancellationToken cancellationToken)
    {
        using var writer = new StringWriter(CultureInfo.InvariantCulture);
        using (var csv = new CsvWriter(writer, CultureInfo.InvariantCulture))
        {
            foreach (var column in columns)
            {
                csv.WriteField(column);
            }
            csv.NextRecord();

            foreach (var row in rows)
            {
                foreach (var column in columns)
                {
                    csv.WriteField(row.TryGetValue(column, out var value) ? value : string.Empty);
                }
                csv.NextRecord();
            }
        }

        await blob.UploadAsync(
            BinaryData.FromString(writer.ToString()),
            overwrite: true,
            cancellationToken: cancellationToken);
        await blob.SetHttpHeadersAsync(
            new BlobHttpHeaders { ContentType = "text/csv; charset=utf-8" },
            cancellationToken: cancellationToken);
    }

    private static Dictionary<string, string> CreateMelissaRequest(
        IReadOnlyDictionary<string, string> row)
    {
        return new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["RecordID"] = Get(row, "RecordID"),
            ["Organization"] = Get(row, "Organization"),
            ["AddressLine1"] = Get(row, "AddressLine1"),
            ["AddressLine2"] = Get(row, "AddressLine2"),
            ["Locality"] = Get(row, "Locality"),
            ["AdministrativeArea"] = Get(row, "AdministrativeArea"),
            ["PostalCode"] = Get(row, "PostalCode"),
            ["Country"] = Get(row, "Country")
        };
    }

    private static string Get(IReadOnlyDictionary<string, string> row, string key) =>
        row.TryGetValue(key, out var value) ? value.Trim() : string.Empty;

    private static string GetString(JsonElement element, string propertyName)
    {
        if (!element.TryGetProperty(propertyName, out var property) ||
            property.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)
        {
            return string.Empty;
        }

        return property.ValueKind == JsonValueKind.String
            ? property.GetString() ?? string.Empty
            : property.ToString();
    }

    private static Dictionary<string, string> Copy(IReadOnlyDictionary<string, string> source)
    {
        var copy = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var pair in source)
        {
            copy[pair.Key] = pair.Value;
        }
        return copy;
    }

    private static void AddRejected(
        ICollection<Dictionary<string, string>> rejectedRows,
        IReadOnlyDictionary<string, string> original,
        string reason,
        string httpStatus,
        string melissaResults)
    {
        var rejected = Copy(original);
        rejected["RejectionReason"] = reason;
        rejected["ApiHttpStatus"] = httpStatus;
        rejected["MelissaResults"] = melissaResults;
        rejectedRows.Add(rejected);
    }

    private static List<string> CombineColumns(
        IEnumerable<string> original,
        IEnumerable<string> additional)
    {
        var result = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var column in original.Concat(additional))
        {
            if (seen.Add(column))
            {
                result.Add(column);
            }
        }
        return result;
    }

    private static string RequiredSetting(string name) =>
        Environment.GetEnvironmentVariable(name) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Required application setting is missing: {name}");
}
