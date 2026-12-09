# Pinned official Python slim image (multi-arch: native linux/arm64 & linux/amd64)
FROM python:3.12.16-slim

ENV PYTHONDONTWRITEBYTECODE=1

RUN pip install --no-cache-dir check-jsonschema==0.40.0 regex==2026.12.8

WORKDIR /repo

ENTRYPOINT ["sh", "-eu", "-c"]
CMD ["python3 .agents/skills/protocol-sync/scripts/test_validate_protocol.py && python3 .agents/skills/protocol-sync/scripts/validate_protocol.py --strict && check-jsonschema --check-metaschema protocol/schema/v1/profile.schema.json protocol/schema/v1/messages.schema.json && check-jsonschema --schemafile protocol/schema/v1/profile.schema.json protocol/fixtures/*.json"]
