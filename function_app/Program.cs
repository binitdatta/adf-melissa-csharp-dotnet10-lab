using AddressCleansing.Functions.Services;
using Azure.Core;
using Azure.Identity;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

var host = new HostBuilder()
    .ConfigureFunctionsWorkerDefaults()
    .ConfigureServices(services =>
    {
        services.AddSingleton<TokenCredential>(_ => new DefaultAzureCredential());
        services.AddSingleton(new HttpClient
        {
            Timeout = TimeSpan.FromSeconds(100)
        });
        services.AddSingleton<AddressCleansingService>();
    })
    .Build();

host.Run();
