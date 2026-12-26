<img src="https://tessaayv79.github.io/assets/art/azure-bicep.svg" width="100%" alt="Traffic reaches a platform that scales from two to five instances.">

# Azure Web Platform with Bicep

[Project brief (PDF)](https://tessaayv79.github.io/briefs/azure-web-platform.pdf) · [Portfolio](https://tessaayv79.github.io)

**Infrastructure as Code for a highly available web application on Azure.**

## What it defines

| Area | Resources |
|---|---|
| Networking | Virtual network with three subnets, network security group, Application Gateway |
| Compute | App Service with CPU-based autoscaling from 2 to 5 instances |
| Database | Azure SQL with a failover group in a second region |
| Storage | Separate accounts for static assets and logs, no public blob access |
| Security | Managed identity, least-privilege role assignment, TLS 1.2 minimum |
| Monitoring | Log Analytics, Application Insights and a CPU alert |

`main.lowcost.bicep` is a smaller version without the gateway and the second region.

## Deploy

```bash
az group create --name virtexai-rg --location canadacentral
az deployment group what-if --resource-group virtexai-rg --template-file main.bicep
az deployment group create  --resource-group virtexai-rg --template-file main.bicep
```

The CLI asks for the SQL administrator password, so it is never stored in the template.
Delete the resource group afterwards to stop charges.

## Status and limitations

- Validated with `az bicep build`. It has not been deployed live.
- The gateway listens on HTTP. Production needs an HTTPS listener with a certificate.
- The SQL firewall allows Azure services. A private endpoint would be safer in production.

## Author

**Tessa Nejla Ayvazoglu** · Waterloo, ON
[LinkedIn](https://linkedin.com/in/tessa-nejla-ayvazoglu) · [GitHub](https://github.com/TessaAyv79)
