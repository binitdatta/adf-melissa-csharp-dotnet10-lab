using System.Text.Json.Serialization;

namespace AddressCleansing.Functions.Models;

public sealed class CleanseRequest
{
    [JsonPropertyName("container")]
    public string Container { get; set; } = string.Empty;

    [JsonPropertyName("inputBlob")]
    public string InputBlob { get; set; } = string.Empty;

    [JsonPropertyName("archiveInput")]
    public bool ArchiveInput { get; set; } = true;
}

public sealed record ProcessSummary(
    string Status,
    string InputBlob,
    string CuratedBlob,
    string RejectedBlob,
    string? ArchivedBlob,
    int InputRecords,
    int CleansedRecords,
    int RejectedRecords,
    DateTimeOffset ProcessedUtc);

internal sealed record PendingRecord(
    Dictionary<string, string> Input,
    Dictionary<string, string> MelissaRequest);
