// Built-in read-only canonical official JSON Schema meta-schemas for
// Draft-07 and Draft 2020-12 (resolved strictly in-memory with zero network or
// local filesystem access).
//
// Third-Party Data Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// All 10 embedded JSON Schema meta-schema documents below are reproduced
// verbatim (ignoring trailing newline) from pinned snapshots of the official
// JSON Schema Specification repository (`https://github.com/json-schema-org/json-schema-spec`),
// dual-licensed upstream under `BSD-3-Clause OR AFL-3.0` and redistributed
// here under the BSD 3-Clause License. See `NOTICE` and
// `LICENSES/JSON-Schema-BSD-3-Clause.txt` in the repository root. The
// surrounding MoonBit lookup helper (`lookup_builtin_metaschema`) remains
// licensed solely under Apache-2.0.
//
// Pinned upstream sources (zero local semantic modifications):
// - DRAFT07_METASCHEMA_JSON: schema.json @ 567f768506aaa33a38e552c85bf0586029ef1b32 (sha256=692e1d165e47afcb5f11b2ce1c639635ffa834035d6ecb6bcf3087481dae8404)
// - DRAFT2020_12_METASCHEMA_JSON: schema.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=41da76f5afb7ce062d248f762463a92f7ca47e4e0f905b224ba6afeef91ded0f)
// - DRAFT2020_12_META_CORE_JSON: meta/core.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=21f79d143fab1f180245c331e5657057045b36794d41fe151e6e4fed65035299)
// - DRAFT2020_12_META_APPLICATOR_JSON: meta/applicator.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=bf273b26f9f735b93ece78f2b61b36676e1d122ce78ab37ad5a2e45dfa1ca2b1)
// - DRAFT2020_12_META_UNEVALUATED_JSON: meta/unevaluated.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=fc99f32188da41689a9382af174dd42e8b255e4374965c157b8286556b4ab2bc)
// - DRAFT2020_12_META_VALIDATION_JSON: meta/validation.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=e921c5b79264d3689af01c1af1ffdf692e09f1c45df90a0f08eb7288c9acdeab)
// - DRAFT2020_12_META_METADATA_JSON: meta/meta-data.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=c664d438a84d58889c8edecd248ce2f945a4bc0e3b087323b11303dc136abfbe)
// - DRAFT2020_12_META_FORMAT_ANNOTATION_JSON: meta/format-annotation.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=5c79404f831dd905c0f40fefac7c6f3e51bf3729b4a876a5c2020178d97f3bcc)
// - DRAFT2020_12_META_FORMAT_ASSERTION_JSON: meta/format-assertion.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=6a5a8e13c605e3eff51f9bf8da18078880d81ff1634e391760ccc2e16ee2146f)
// - DRAFT2020_12_META_CONTENT_JSON: meta/content.json @ 601a66c8b0f25246bf0e1fb488c5b5f030a79b72 (sha256=a10456605b2b5bb12a1b4dcfc0300f02f54d3e8bb3646bed7724583866627682)
//
// Copyright (c) 2022 JSON Schema Specification Authors
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
// 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
// TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
// LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
// NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/567f768506aaa33a38e552c85bf0586029ef1b32/schema.json
const DRAFT07_METASCHEMA_JSON : String =
  #|{
  #|    "$schema": "http://json-schema.org/draft-07/schema#",
  #|    "$id": "http://json-schema.org/draft-07/schema#",
  #|    "title": "Core schema meta-schema",
  #|    "definitions": {
  #|        "schemaArray": {
  #|            "type": "array",
  #|            "minItems": 1,
  #|            "items": { "$ref": "#" }
  #|        },
  #|        "nonNegativeInteger": {
  #|            "type": "integer",
  #|            "minimum": 0
  #|        },
  #|        "nonNegativeIntegerDefault0": {
  #|            "allOf": [
  #|                { "$ref": "#/definitions/nonNegativeInteger" },
  #|                { "default": 0 }
  #|            ]
  #|        },
  #|        "simpleTypes": {
  #|            "enum": [
  #|                "array",
  #|                "boolean",
  #|                "integer",
  #|                "null",
  #|                "number",
  #|                "object",
  #|                "string"
  #|            ]
  #|        },
  #|        "stringArray": {
  #|            "type": "array",
  #|            "items": { "type": "string" },
  #|            "uniqueItems": true,
  #|            "default": []
  #|        }
  #|    },
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "$id": {
  #|            "type": "string",
  #|            "format": "uri-reference"
  #|        },
  #|        "$schema": {
  #|            "type": "string",
  #|            "format": "uri"
  #|        },
  #|        "$ref": {
  #|            "type": "string",
  #|            "format": "uri-reference"
  #|        },
  #|        "$comment": {
  #|            "type": "string"
  #|        },
  #|        "title": {
  #|            "type": "string"
  #|        },
  #|        "description": {
  #|            "type": "string"
  #|        },
  #|        "default": true,
  #|        "readOnly": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "writeOnly": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "examples": {
  #|            "type": "array",
  #|            "items": true
  #|        },
  #|        "multipleOf": {
  #|            "type": "number",
  #|            "exclusiveMinimum": 0
  #|        },
  #|        "maximum": {
  #|            "type": "number"
  #|        },
  #|        "exclusiveMaximum": {
  #|            "type": "number"
  #|        },
  #|        "minimum": {
  #|            "type": "number"
  #|        },
  #|        "exclusiveMinimum": {
  #|            "type": "number"
  #|        },
  #|        "maxLength": { "$ref": "#/definitions/nonNegativeInteger" },
  #|        "minLength": { "$ref": "#/definitions/nonNegativeIntegerDefault0" },
  #|        "pattern": {
  #|            "type": "string",
  #|            "format": "regex"
  #|        },
  #|        "additionalItems": { "$ref": "#" },
  #|        "items": {
  #|            "anyOf": [
  #|                { "$ref": "#" },
  #|                { "$ref": "#/definitions/schemaArray" }
  #|            ],
  #|            "default": true
  #|        },
  #|        "maxItems": { "$ref": "#/definitions/nonNegativeInteger" },
  #|        "minItems": { "$ref": "#/definitions/nonNegativeIntegerDefault0" },
  #|        "uniqueItems": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "contains": { "$ref": "#" },
  #|        "maxProperties": { "$ref": "#/definitions/nonNegativeInteger" },
  #|        "minProperties": { "$ref": "#/definitions/nonNegativeIntegerDefault0" },
  #|        "required": { "$ref": "#/definitions/stringArray" },
  #|        "additionalProperties": { "$ref": "#" },
  #|        "definitions": {
  #|            "type": "object",
  #|            "additionalProperties": { "$ref": "#" },
  #|            "default": {}
  #|        },
  #|        "properties": {
  #|            "type": "object",
  #|            "additionalProperties": { "$ref": "#" },
  #|            "default": {}
  #|        },
  #|        "patternProperties": {
  #|            "type": "object",
  #|            "additionalProperties": { "$ref": "#" },
  #|            "propertyNames": { "format": "regex" },
  #|            "default": {}
  #|        },
  #|        "dependencies": {
  #|            "type": "object",
  #|            "additionalProperties": {
  #|                "anyOf": [
  #|                    { "$ref": "#" },
  #|                    { "$ref": "#/definitions/stringArray" }
  #|                ]
  #|            }
  #|        },
  #|        "propertyNames": { "$ref": "#" },
  #|        "const": true,
  #|        "enum": {
  #|            "type": "array",
  #|            "items": true,
  #|            "minItems": 1,
  #|            "uniqueItems": true
  #|        },
  #|        "type": {
  #|            "anyOf": [
  #|                { "$ref": "#/definitions/simpleTypes" },
  #|                {
  #|                    "type": "array",
  #|                    "items": { "$ref": "#/definitions/simpleTypes" },
  #|                    "minItems": 1,
  #|                    "uniqueItems": true
  #|                }
  #|            ]
  #|        },
  #|        "format": { "type": "string" },
  #|        "contentMediaType": { "type": "string" },
  #|        "contentEncoding": { "type": "string" },
  #|        "if": { "$ref": "#" },
  #|        "then": { "$ref": "#" },
  #|        "else": { "$ref": "#" },
  #|        "allOf": { "$ref": "#/definitions/schemaArray" },
  #|        "anyOf": { "$ref": "#/definitions/schemaArray" },
  #|        "oneOf": { "$ref": "#/definitions/schemaArray" },
  #|        "not": { "$ref": "#" }
  #|    },
  #|    "default": true
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/schema.json
const DRAFT2020_12_METASCHEMA_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/schema",
  #|    "$vocabulary": {
  #|        "https://json-schema.org/draft/2020-12/vocab/core": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/applicator": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/unevaluated": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/validation": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/meta-data": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/format-annotation": true,
  #|        "https://json-schema.org/draft/2020-12/vocab/content": true
  #|    },
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Core and Validation specifications meta-schema",
  #|    "allOf": [
  #|        {"$ref": "meta/core"},
  #|        {"$ref": "meta/applicator"},
  #|        {"$ref": "meta/unevaluated"},
  #|        {"$ref": "meta/validation"},
  #|        {"$ref": "meta/meta-data"},
  #|        {"$ref": "meta/format-annotation"},
  #|        {"$ref": "meta/content"}
  #|    ],
  #|    "type": ["object", "boolean"],
  #|    "$comment": "This meta-schema also defines keywords that have appeared in previous drafts in order to prevent incompatible extensions as they remain in common use.",
  #|    "properties": {
  #|        "definitions": {
  #|            "$comment": "\"definitions\" has been replaced by \"$defs\".",
  #|            "type": "object",
  #|            "additionalProperties": { "$dynamicRef": "#meta" },
  #|            "deprecated": true,
  #|            "default": {}
  #|        },
  #|        "dependencies": {
  #|            "$comment": "\"dependencies\" has been split and replaced by \"dependentSchemas\" and \"dependentRequired\" in order to serve their differing semantics.",
  #|            "type": "object",
  #|            "additionalProperties": {
  #|                "anyOf": [
  #|                    { "$dynamicRef": "#meta" },
  #|                    { "$ref": "meta/validation#/$defs/stringArray" }
  #|                ]
  #|            },
  #|            "deprecated": true,
  #|            "default": {}
  #|        },
  #|        "$recursiveAnchor": {
  #|            "$comment": "\"$recursiveAnchor\" has been replaced by \"$dynamicAnchor\".",
  #|            "$ref": "meta/core#/$defs/anchorString",
  #|            "deprecated": true
  #|        },
  #|        "$recursiveRef": {
  #|            "$comment": "\"$recursiveRef\" has been replaced by \"$dynamicRef\".",
  #|            "$ref": "meta/core#/$defs/uriReferenceString",
  #|            "deprecated": true
  #|        }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/core.json
const DRAFT2020_12_META_CORE_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/core",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Core vocabulary meta-schema",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "$id": {
  #|            "$ref": "#/$defs/uriReferenceString",
  #|            "$comment": "Non-empty fragments not allowed.",
  #|            "pattern": "^[^#]*#?$"
  #|        },
  #|        "$schema": { "$ref": "#/$defs/uriString" },
  #|        "$ref": { "$ref": "#/$defs/uriReferenceString" },
  #|        "$anchor": { "$ref": "#/$defs/anchorString" },
  #|        "$dynamicRef": { "$ref": "#/$defs/uriReferenceString" },
  #|        "$dynamicAnchor": { "$ref": "#/$defs/anchorString" },
  #|        "$vocabulary": {
  #|            "type": "object",
  #|            "propertyNames": { "$ref": "#/$defs/uriString" },
  #|            "additionalProperties": {
  #|                "type": "boolean"
  #|            }
  #|        },
  #|        "$comment": {
  #|            "type": "string"
  #|        },
  #|        "$defs": {
  #|            "type": "object",
  #|            "additionalProperties": { "$dynamicRef": "#meta" }
  #|        }
  #|    },
  #|    "$defs": {
  #|        "anchorString": {
  #|            "type": "string",
  #|            "pattern": "^[A-Za-z_][-A-Za-z0-9._]*$"
  #|        },
  #|        "uriString": {
  #|            "type": "string",
  #|            "format": "uri"
  #|        },
  #|        "uriReferenceString": {
  #|            "type": "string",
  #|            "format": "uri-reference"
  #|        }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/applicator.json
const DRAFT2020_12_META_APPLICATOR_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/applicator",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Applicator vocabulary meta-schema",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "prefixItems": { "$ref": "#/$defs/schemaArray" },
  #|        "items": { "$dynamicRef": "#meta" },
  #|        "contains": { "$dynamicRef": "#meta" },
  #|        "additionalProperties": { "$dynamicRef": "#meta" },
  #|        "properties": {
  #|            "type": "object",
  #|            "additionalProperties": { "$dynamicRef": "#meta" },
  #|            "default": {}
  #|        },
  #|        "patternProperties": {
  #|            "type": "object",
  #|            "additionalProperties": { "$dynamicRef": "#meta" },
  #|            "propertyNames": { "format": "regex" },
  #|            "default": {}
  #|        },
  #|        "dependentSchemas": {
  #|            "type": "object",
  #|            "additionalProperties": { "$dynamicRef": "#meta" },
  #|            "default": {}
  #|        },
  #|        "propertyNames": { "$dynamicRef": "#meta" },
  #|        "if": { "$dynamicRef": "#meta" },
  #|        "then": { "$dynamicRef": "#meta" },
  #|        "else": { "$dynamicRef": "#meta" },
  #|        "allOf": { "$ref": "#/$defs/schemaArray" },
  #|        "anyOf": { "$ref": "#/$defs/schemaArray" },
  #|        "oneOf": { "$ref": "#/$defs/schemaArray" },
  #|        "not": { "$dynamicRef": "#meta" }
  #|    },
  #|    "$defs": {
  #|        "schemaArray": {
  #|            "type": "array",
  #|            "minItems": 1,
  #|            "items": { "$dynamicRef": "#meta" }
  #|        }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/unevaluated.json
const DRAFT2020_12_META_UNEVALUATED_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/unevaluated",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Unevaluated applicator vocabulary meta-schema",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "unevaluatedItems": { "$dynamicRef": "#meta" },
  #|        "unevaluatedProperties": { "$dynamicRef": "#meta" }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/validation.json
const DRAFT2020_12_META_VALIDATION_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/validation",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Validation vocabulary meta-schema",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "type": {
  #|            "anyOf": [
  #|                { "$ref": "#/$defs/simpleTypes" },
  #|                {
  #|                    "type": "array",
  #|                    "items": { "$ref": "#/$defs/simpleTypes" },
  #|                    "minItems": 1,
  #|                    "uniqueItems": true
  #|                }
  #|            ]
  #|        },
  #|        "const": true,
  #|        "enum": {
  #|            "type": "array",
  #|            "items": true
  #|        },
  #|        "multipleOf": {
  #|            "type": "number",
  #|            "exclusiveMinimum": 0
  #|        },
  #|        "maximum": {
  #|            "type": "number"
  #|        },
  #|        "exclusiveMaximum": {
  #|            "type": "number"
  #|        },
  #|        "minimum": {
  #|            "type": "number"
  #|        },
  #|        "exclusiveMinimum": {
  #|            "type": "number"
  #|        },
  #|        "maxLength": { "$ref": "#/$defs/nonNegativeInteger" },
  #|        "minLength": { "$ref": "#/$defs/nonNegativeIntegerDefault0" },
  #|        "pattern": {
  #|            "type": "string",
  #|            "format": "regex"
  #|        },
  #|        "maxItems": { "$ref": "#/$defs/nonNegativeInteger" },
  #|        "minItems": { "$ref": "#/$defs/nonNegativeIntegerDefault0" },
  #|        "uniqueItems": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "maxContains": { "$ref": "#/$defs/nonNegativeInteger" },
  #|        "minContains": {
  #|            "$ref": "#/$defs/nonNegativeInteger",
  #|            "default": 1
  #|        },
  #|        "maxProperties": { "$ref": "#/$defs/nonNegativeInteger" },
  #|        "minProperties": { "$ref": "#/$defs/nonNegativeIntegerDefault0" },
  #|        "required": { "$ref": "#/$defs/stringArray" },
  #|        "dependentRequired": {
  #|            "type": "object",
  #|            "additionalProperties": {
  #|                "$ref": "#/$defs/stringArray"
  #|            }
  #|        }
  #|    },
  #|    "$defs": {
  #|        "nonNegativeInteger": {
  #|            "type": "integer",
  #|            "minimum": 0
  #|        },
  #|        "nonNegativeIntegerDefault0": {
  #|            "$ref": "#/$defs/nonNegativeInteger",
  #|            "default": 0
  #|        },
  #|        "simpleTypes": {
  #|            "enum": [
  #|                "array",
  #|                "boolean",
  #|                "integer",
  #|                "null",
  #|                "number",
  #|                "object",
  #|                "string"
  #|            ]
  #|        },
  #|        "stringArray": {
  #|            "type": "array",
  #|            "items": { "type": "string" },
  #|            "uniqueItems": true,
  #|            "default": []
  #|        }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/meta-data.json
const DRAFT2020_12_META_METADATA_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/meta-data",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Meta-data vocabulary meta-schema",
  #|
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "title": {
  #|            "type": "string"
  #|        },
  #|        "description": {
  #|            "type": "string"
  #|        },
  #|        "default": true,
  #|        "deprecated": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "readOnly": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "writeOnly": {
  #|            "type": "boolean",
  #|            "default": false
  #|        },
  #|        "examples": {
  #|            "type": "array",
  #|            "items": true
  #|        }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/format-annotation.json
const DRAFT2020_12_META_FORMAT_ANNOTATION_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/format-annotation",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Format vocabulary meta-schema for annotation results",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "format": { "type": "string" }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/format-assertion.json
const DRAFT2020_12_META_FORMAT_ASSERTION_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/format-assertion",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Format vocabulary meta-schema for assertion results",
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "format": { "type": "string" }
  #|    }
  #|}

///|
// Source: https://github.com/json-schema-org/json-schema-spec/blob/601a66c8b0f25246bf0e1fb488c5b5f030a79b72/meta/content.json
const DRAFT2020_12_META_CONTENT_JSON : String =
  #|{
  #|    "$schema": "https://json-schema.org/draft/2020-12/schema",
  #|    "$id": "https://json-schema.org/draft/2020-12/meta/content",
  #|    "$dynamicAnchor": "meta",
  #|
  #|    "title": "Content vocabulary meta-schema",
  #|
  #|    "type": ["object", "boolean"],
  #|    "properties": {
  #|        "contentEncoding": { "type": "string" },
  #|        "contentMediaType": { "type": "string" },
  #|        "contentSchema": { "$dynamicRef": "#meta" }
  #|    }
  #|}

///|
fn lookup_builtin_metaschema(uri : String) -> String? {
  match uri {
    "http://json-schema.org/draft-07/schema"
    | "https://json-schema.org/draft-07/schema" => Some(DRAFT07_METASCHEMA_JSON)
    "https://json-schema.org/draft/2020-12/schema" =>
      Some(DRAFT2020_12_METASCHEMA_JSON)
    "https://json-schema.org/draft/2020-12/meta/core" =>
      Some(DRAFT2020_12_META_CORE_JSON)
    "https://json-schema.org/draft/2020-12/meta/applicator" =>
      Some(DRAFT2020_12_META_APPLICATOR_JSON)
    "https://json-schema.org/draft/2020-12/meta/unevaluated" =>
      Some(DRAFT2020_12_META_UNEVALUATED_JSON)
    "https://json-schema.org/draft/2020-12/meta/validation" =>
      Some(DRAFT2020_12_META_VALIDATION_JSON)
    "https://json-schema.org/draft/2020-12/meta/meta-data" =>
      Some(DRAFT2020_12_META_METADATA_JSON)
    "https://json-schema.org/draft/2020-12/meta/format-annotation" =>
      Some(DRAFT2020_12_META_FORMAT_ANNOTATION_JSON)
    "https://json-schema.org/draft/2020-12/meta/format-assertion" =>
      Some(DRAFT2020_12_META_FORMAT_ASSERTION_JSON)
    "https://json-schema.org/draft/2020-12/meta/content" =>
      Some(DRAFT2020_12_META_CONTENT_JSON)
    _ => None
  }
}
