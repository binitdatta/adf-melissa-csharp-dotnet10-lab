# Azure Data Factory + Melissa Address Cleansing Lab — C# .NET 10

This is an independent C# version of the original Python lab. It preserves the same numbered Bash-script workflow and the same ADF, ADLS Gen2, Key Vault, managed identity, and Melissa API architecture. The Azure Function implementation is a compiled **C# .NET 10 isolated-worker** project suitable for JetBrains Rider.

## Project structure

```text
adf-melissa-csharp-dotnet10-lab/
├── AddressCleansing.DotNet10.sln
├── config.env.example
├── sample-data/
│   └── address-input-melissa-lab.csv
├── function_app/
│   ├── AddressCleansing.Functions.csproj
│   ├── Program.cs
│   ├── Functions/
│   ├── Models/
│   ├── Services/
│   ├── host.json
│   └── local.settings.json.example
├── adf/
│   ├── linkedService/
│   ├── dataset/
│   └── pipeline/
└── scripts/
    ├── 01-provision.sh
    ├── 02-upload-csv.sh
    ├── 03-deploy-function.sh
    ├── 04-deploy-adf.sh
    ├── 05-run-and-monitor.sh
    ├── 06-download-results.sh
    └── 99-cleanup.sh
```

## Solution Architecture

The following diagram illustrates the layered architecture and end-to-end processing flow for the Azure Data Factory and C# .NET 10 Melissa address-cleansing solution.

<p align="center">
  <img
    src="./images/train_the_mind.png"
    alt="ADF Melissa Address Cleansing Architecture"
    width="100%"
  />
</p>

## What changed from the Python lab

The script names, order, ADF pipeline, sample CSV, storage folders, Key Vault secrets, and runtime behavior remain the same. Only the language-specific pieces changed:

1. `01-provision.sh` creates a Flex Consumption Function App with runtime `dotnet-isolated` and version `10.0`.
2. `03-deploy-function.sh` runs `dotnet publish`, zips the compiled publish output, and deploys it with the same Azure CLI `config-zip` mechanism.
3. The Function source is now C# and targets `net10.0`.
4. This independent lab uses a different default resource group and C#-specific resource-name prefixes.

## Prerequisites on macOS

```bash
brew update
brew install azure-cli
brew install --cask dotnet-sdk
brew tap azure/functions
brew install azure-functions-core-tools@4
```

Verify:

```bash
az version
dotnet --version
func --version
python3 --version
zip -v | head
```

The .NET SDK version must begin with `10.`.

## Authenticate Azure CLI

```bash
az login
az account list --output table
az account set --subscription "YOUR-SUBSCRIPTION-ID"
az account show --output table
```

## Open in JetBrains Rider

1. Extract the ZIP.
2. Open Rider.
3. Select **Open**.
4. Open `AddressCleansing.DotNet10.sln`.
5. Allow Rider to restore NuGet packages.
6. Build the solution with **Build → Build Solution**.

Execute the cloud lab through Rider's integrated terminal or a normal macOS terminal.

## Prepare configuration

```bash
cp config.env.example config.env
chmod +x scripts/*.sh
```

Review `config.env`. Leave globally unique resource names blank so `01-provision.sh` generates them. Use Melissa's **License Key Using Credits** when prompted.

## Run the lab in order

```bash
./scripts/01-provision.sh
./scripts/02-upload-csv.sh
./scripts/03-deploy-function.sh
./scripts/04-deploy-adf.sh
./scripts/05-run-and-monitor.sh
./scripts/06-download-results.sh
```

The input has 12 rows. Eleven have all required fields. Record 4 intentionally has no postal code and should appear in the rejected CSV.

## Script responsibilities

### `01-provision.sh`
Creates the resource group, ADLS Gen2 account, Function storage, Key Vault, Data Factory, system-assigned managed identities, RBAC assignments, and a Flex Consumption Function App configured for `dotnet-isolated` 10.0.

### `02-upload-csv.sh`
Uploads `sample-data/address-input-melissa-lab.csv` to `landing/input`.

### `03-deploy-function.sh`
Builds the C# project using `dotnet publish`, zips the compiled publish output, deploys it with `az functionapp deployment source config-zip`, generates a Function key, and stores that key in Key Vault.

### `04-deploy-adf.sh`
Deploys the ADLS linked service, binary dataset, and address-cleansing pipeline.

### `05-run-and-monitor.sh`
Starts the pipeline, polls until completion, and lists curated, rejected, and archived files.

### `06-download-results.sh`
Downloads all result directories to the local `results` folder.

### `99-cleanup.sh`
Deletes the independent C# lab resource group after the user types `DELETE`.

## Local execution

Provision the Azure resources and upload the CSV first. Then:

```bash
cp function_app/local.settings.json.example function_app/local.settings.json
```

Replace the storage-account and Key Vault placeholders using `config.env`. Run `az login`, then from `function_app`:

```bash
dotnet restore
func start
```

The local endpoint is normally:

```text
http://localhost:7071/api/cleanse-addresses
```

ADF sends:

```json
{
  "container": "address-cleansing",
  "inputBlob": "landing/input/address-input-melissa-lab.csv",
  "archiveInput": true
}
```

## Verify .NET 10 is available in the region

```bash
source config.env
az functionapp list-flexconsumption-runtimes \
  --location "$LOCATION" \
  --runtime dotnet-isolated \
  --query '[].version' \
  --output table
```

Confirm that `10.0` is listed before provisioning.

## Build independently

```bash
dotnet restore AddressCleansing.DotNet10.sln
dotnet build AddressCleansing.DotNet10.sln --configuration Release
```

## Security model

ADF receives `Storage Blob Data Reader` and `Key Vault Secrets User`. The Function receives `Storage Blob Data Contributor` and `Key Vault Secrets User`. The Melissa key and Function invocation key remain in Key Vault.

## Cleanup and cost verification

```bash
./scripts/99-cleanup.sh
source config.env
az group exists --name "$RESOURCE_GROUP"
```

Continue checking until the result is `false`.
