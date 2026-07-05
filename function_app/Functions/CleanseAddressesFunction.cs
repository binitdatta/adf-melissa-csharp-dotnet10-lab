using System.Net;
using System.Text;
using System.Text.Json;
using AddressCleansing.Functions.Models;
using AddressCleansing.Functions.Services;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Azure.Functions.Worker.Http;
using Microsoft.Extensions.Logging;

namespace AddressCleansing.Functions.Functions;

public sealed class CleanseAddressesFunction
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private readonly AddressCleansingService _service;
    private readonly ILogger<CleanseAddressesFunction> _logger;

    public CleanseAddressesFunction(
        AddressCleansingService service,
        ILogger<CleanseAddressesFunction> logger)
    {
        _service = service;
        _logger = logger;
    }

    [Function("CleanseAddresses")]
    public async Task<HttpResponseData> RunAsync(
        [HttpTrigger(AuthorizationLevel.Function, "post", Route = "cleanse-addresses")]
        HttpRequestData request,
        CancellationToken cancellationToken)
    {
        try
        {
            var payload = await JsonSerializer.DeserializeAsync<CleanseRequest>(
                request.Body,
                JsonOptions,
                cancellationToken);

            if (payload is null ||
                string.IsNullOrWhiteSpace(payload.Container) ||
                string.IsNullOrWhiteSpace(payload.InputBlob))
            {
                return await WriteJsonAsync(
                    request,
                    HttpStatusCode.BadRequest,
                    new { error = "container and inputBlob are required." },
                    cancellationToken);
            }

            var summary = await _service.ProcessAsync(payload, cancellationToken);
            return await WriteJsonAsync(
                request,
                HttpStatusCode.OK,
                summary,
                cancellationToken);
        }
        catch (Exception exception)
        {
            _logger.LogError(exception, "Address cleansing failed.");
            return await WriteJsonAsync(
                request,
                HttpStatusCode.InternalServerError,
                new { error = exception.Message },
                cancellationToken);
        }
    }

    private static async Task<HttpResponseData> WriteJsonAsync(
        HttpRequestData request,
        HttpStatusCode statusCode,
        object value,
        CancellationToken cancellationToken)
    {
        var response = request.CreateResponse(statusCode);
        response.Headers.Add("Content-Type", "application/json; charset=utf-8");
        var payload = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(value, JsonOptions));
        await response.Body.WriteAsync(payload, cancellationToken);
        return response;
    }
}
