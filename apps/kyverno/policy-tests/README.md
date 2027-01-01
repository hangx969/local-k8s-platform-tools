# Installing cli
kubectl krew install kyverno
# CI uses the CLI of the deployed Kyverno version, see .github/workflows/validate-charts.yml

# Running tests
kubectl kyverno test . -f kyverno-test-image.yaml
kubectl kyverno test . -f kyverno-test-resource.yaml
kubectl kyverno test . -f kyverno-test-mutate-security.yaml
kubectl kyverno test . -f kyverno-test-validate-security.yaml
kubectl kyverno test . -f kyverno-test-validate-security-baseline.yaml
kubectl kyverno test . -f kyverno-test-traceability.yaml
