# Contributing

Thank you for your interest in the Cognitive Teleportation PoC.

## How to Contribute

1. **Fork** the repository
2. **Create** a feature branch (`git checkout -b feature/your-feature`)
3. **Commit** your changes with clear commit messages
4. **Test** your changes against at least one cloud provider
5. **Submit** a pull request with a description of what you changed and why

## Guidelines

### Code Quality
- Terraform: Run `terraform fmt` and `terraform validate` before committing
- Python: Follow PEP 8, use type hints, include docstrings
- Kubernetes YAML: Validate with `kubectl apply --dry-run=client`
- Bash scripts: Use `shellcheck` for linting

### Documentation
- Update SKILLS.md if you add a new technology component
- Update REQUIREMENTS.md if you add new prerequisites or change versions
- Update the whitepaper if architectural changes are made

### Security
- Never commit credentials, API keys, or secrets
- Use cloud-native identity mechanisms (IRSA, Managed Identity)
- Report security issues via private advisory, not public issues

### Testing
- Provide evidence that your change works (screenshots, logs, or test output)
- Ensure changes are backwards-compatible with existing deployments
- Test on at least one cloud provider before submitting

## Questions?

Open a GitHub Discussion or reach out via the LinkedIn newsletter [Agentic AI and Data Persistence](https://www.linkedin.com/newsletters/agentic-ai-and-data-persistence).
