# Security Policy

## Reporting a vulnerability

Do not report security vulnerabilities through public GitHub issues.

Email [support@coplane.com](mailto:support@coplane.com) with the subject `Security vulnerability: terraform-azurerm-coplane-platform`. Include the affected module version, a description of the issue and its impact, reproduction steps, and any known mitigations.

CoPlane will acknowledge the report, investigate it, and coordinate remediation and disclosure with the reporter.

## Using the module securely

Pin the module to an immutable release, review the Terraform plan before applying upgrades, and use the latest supported release when security fixes are published. Customer-specific security scanning, policy checks, and deployment approvals remain part of the customer-managed Terraform pipeline.
