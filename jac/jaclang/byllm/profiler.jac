import inspect;
import json;
import re;

import from enum { Enum, StrEnum }
import from types { UnionType }
import from typing { Union, get_args, get_origin, get_type_hints }

enum TaskCategory(StrEnum) {
    CLASSIFICATION = "classification",
    EXTRACTION = "extraction",
    STRUCTURED_GENERATION = "structured_generation",
    SUMMARIZATION = "summarization",
    COMPLEX_REASONING = "complex_reasoning",
    GENERAL = "general"
}

enum ReturnTypeKind(StrEnum) {
    STR = "str",
    PRIMITIVE = "primitive",
    ENUM = "enum",
    OBJECT = "object",
    COLLECTION = "collection",
    UNION = "union",
    IMAGE = "image",
    NONE = "none"
}

enum InputStructure(StrEnum) {
    SHORT_SCALAR = "short_scalar",
    LONG_TEXT = "long_text",
    STRUCTURED_OBJECT = "structured_object",
    COLLECTION = "collection",
    MULTI_TURN = "multi_turn",
    MULTIMODAL = "multimodal"
}

obj SchemaComplexity {
    has field_count: int = 0,
        required_field_count: int = 0,
        nesting_depth: int = 0,
        has_nested_objects: bool = False,
        has_collections: bool = False,
        has_unions: bool = False,
        enum_count: int = 0,
        complexity_score: float = 0.0;

    def to_dict -> dict[str, any];
}

obj TaskProfile {
    has function_name: str = "unknown",
        module_name: str = "",
        func_semstr: str = "",
        param_types: dict[str, str] = {},
        param_semstrs: dict[str, str] = {},
        param_count: int = 0,
        has_structured_input: bool = False,
        return_type_name: str = "None",
        return_kind: ReturnTypeKind = ReturnTypeKind.NONE,
        return_semstr: str = "",
        enum_cardinality: int = 0,
        schema_complexity: SchemaComplexity = SchemaComplexity(),
        tool_count: int = 0,
        tool_names: list[str] = [],
        has_mtir: bool = False,
        static_reasoning_score: float = 0.0,
        static_reasoning_indicators: list[str] = [],
        task_category: TaskCategory = TaskCategory.GENERAL,
        static_difficulty_score: float = 0.0,
        input_char_count: int = 0,
        raw_arg_char_count: int = 0,
        estimated_input_tokens: int = 0,
        input_structure: InputStructure = InputStructure.SHORT_SCALAR,
        input_item_count: int = 0,
        input_nesting_depth: int = 0,
        has_media_input: bool = False,
        conversation_turns: int = 0,
        dynamic_reasoning_score: float = 0.0,
        dynamic_reasoning_indicators: list[str] = [],
        dynamic_complexity_delta: float = 0.0,
        reasoning_score: float = 0.0,
        reasoning_indicators: list[str] = [],
        include_dynamic: bool = True;

    def to_dict -> dict[str, any];
}

def _tokenize_identifier(name: str) -> list[str];

def _keyword_hits(text: str, keywords: tuple[str, ...]) -> list[str];

def _classify_return_kind(resp_type: type | None) -> tuple[ReturnTypeKind, int];

def _is_structured_type_info(info: object) -> bool;

def _is_structured_py_type(ty: object) -> bool;

def _walk_json_schema(schema_node: object, depth: int = 0) -> dict[str, any];

def _walk_semantic_type(
    info: object, depth: int = 0, seen: set[str] | None = None
) -> dict[str, any];

def _compute_schema_complexity(
    mt_run: MTRuntime, return_kind: ReturnTypeKind, enum_cardinality: int
) -> SchemaComplexity;

def _analyze_runtime_value(
    val: object, depth: int = 0
) -> tuple[int, int, int, bool, list[str]];

def _extract_non_system_text(messages: list[any]) -> tuple[str, int, bool];

def _categorize_task(
    return_kind: ReturnTypeKind,
    resp_type: type | None,
    schema_complexity: SchemaComplexity,
    tool_count: int,
    static_text: str,
    static_reasoning_score: float
) -> TaskCategory;

def:pub profile_operation(
    mt_run: MTRuntime, include_dynamic: bool = True
) -> TaskProfile;
