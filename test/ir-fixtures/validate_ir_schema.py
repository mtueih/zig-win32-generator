#!/usr/bin/env python3
"""Small dependency-free validator for the JSON Schema subset used by this repo."""

import json
import re
import sys


class ValidationError(Exception):
    pass


def json_path(path):
    return path or "$"


def check(schema, value, root, path="$", depth=0):
    if depth > 256:
        raise ValidationError(f"{json_path(path)}: schema/data nesting exceeds validator limit")
    if not isinstance(schema, dict):
        return
    if "$ref" in schema:
        ref = schema["$ref"]
        if not ref.startswith("#/"):
            raise ValidationError(f"{json_path(path)}: unsupported non-local $ref {ref!r}")
        target = root
        for component in ref[2:].split("/"):
            component = component.replace("~1", "/").replace("~0", "~")
            if not isinstance(target, dict) or component not in target:
                raise ValidationError(f"{json_path(path)}: unresolved $ref {ref!r}")
            target = target[component]
        check(target, value, root, path, depth + 1)

    allowed_types = schema.get("type")
    if allowed_types is not None:
        if isinstance(allowed_types, str):
            allowed_types = [allowed_types]
        type_ok = any(matches_type(value, kind) for kind in allowed_types)
        if not type_ok:
            raise ValidationError(f"{json_path(path)}: expected type {' or '.join(allowed_types)}")

    if "const" in schema and not json_equal(value, schema["const"]):
        raise ValidationError(f"{json_path(path)}: expected constant {schema['const']!r}")
    if "enum" in schema and not any(json_equal(value, candidate) for candidate in schema["enum"]):
        raise ValidationError(f"{json_path(path)}: value {value!r} is not in enum")

    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in schema and value < schema["minimum"]:
            raise ValidationError(f"{json_path(path)}: value is below minimum {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            raise ValidationError(f"{json_path(path)}: value is above maximum {schema['maximum']}")
    if "pattern" in schema and isinstance(value, str):
        if re.search(schema["pattern"], value) is None:
            raise ValidationError(f"{json_path(path)}: string does not match pattern {schema['pattern']!r}")

    if isinstance(value, dict):
        for required in schema.get("required", []):
            if required not in value:
                raise ValidationError(f"{json_path(path)}.{required}: required property is missing")
        properties = schema.get("properties", {})
        for key, child in value.items():
            child_path = f"{json_path(path)}.{key}"
            if key in properties:
                check(properties[key], child, root, child_path, depth + 1)
            elif schema.get("additionalProperties") is False:
                raise ValidationError(f"{child_path}: additional property is not allowed")
            elif isinstance(schema.get("additionalProperties"), dict):
                check(schema["additionalProperties"], child, root, child_path, depth + 1)

    if isinstance(value, list) and isinstance(schema.get("items"), dict):
        for index, child in enumerate(value):
            check(schema["items"], child, root, f"{json_path(path)}[{index}]", depth + 1)

    for keyword in ("allOf", "anyOf", "oneOf"):
        if keyword not in schema:
            continue
        branches = schema[keyword]
        successes = 0
        failures = []
        for branch in branches:
            try:
                check(branch, value, root, path, depth + 1)
                successes += 1
            except ValidationError as error:
                failures.append(str(error))
        if keyword == "allOf" and successes != len(branches):
            raise ValidationError(f"{json_path(path)}: allOf failed: {'; '.join(failures)}")
        if keyword == "anyOf" and successes == 0:
            raise ValidationError(f"{json_path(path)}: no anyOf branch matched: {'; '.join(failures)}")
        if keyword == "oneOf" and successes != 1:
            details = "; ".join(failures)
            raise ValidationError(
                f"{json_path(path)}: expected exactly one oneOf branch to match, got {successes}"
                + (f"; branch errors: {details}" if details else "")
            )

    if "if" in schema:
        try:
            check(schema["if"], value, root, path, depth + 1)
            condition_matches = True
        except ValidationError:
            condition_matches = False
        selected = "then" if condition_matches else "else"
        if selected in schema:
            check(schema[selected], value, root, path, depth + 1)


def matches_type(value, kind):
    if kind == "object":
        return isinstance(value, dict)
    if kind == "array":
        return isinstance(value, list)
    if kind == "string":
        return isinstance(value, str)
    if kind == "boolean":
        return isinstance(value, bool)
    if kind == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if kind == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if kind == "null":
        return value is None
    raise ValidationError(f"unsupported schema type {kind!r}")


def json_equal(left, right):
    # Python considers bool equal to integer 0/1; JSON Schema does not.
    if isinstance(left, bool) != isinstance(right, bool):
        return False
    return left == right


def load_json(path):
    try:
        with open(path, "r", encoding="utf-8") as source:
            return json.load(source)
    except (OSError, json.JSONDecodeError) as error:
        raise ValidationError(f"{path}: {error}") from error


def main(argv):
    if len(argv) != 4:
        print("usage: validate_ir_schema.py SCHEMA MANIFEST RECORDS", file=sys.stderr)
        return 2
    schema_path, manifest_path, records_path = argv[1:]
    try:
        schema = load_json(schema_path)
        check(schema, load_json(manifest_path), schema, f"{manifest_path}")
        print(f"Validated manifest: {manifest_path}")
        record_schema = {"$ref": "#/$defs/record"}
        with open(records_path, "r", encoding="utf-8") as source:
            count = 0
            for line_number, line in enumerate(source, 1):
                if not line.strip():
                    raise ValidationError(f"{records_path}:{line_number}: blank JSONL line")
                try:
                    record = json.loads(line)
                except json.JSONDecodeError as error:
                    raise ValidationError(f"{records_path}:{line_number}: {error}") from error
                check(record_schema, record, schema, f"{records_path}:{line_number}")
                count += 1
        print(f"Validated {count} JSONL records: {records_path}")
        return 0
    except ValidationError as error:
        print(f"IR schema validation failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
