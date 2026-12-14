glob _CHARS_PER_TOKEN_EST: int = 4,
     _CLASSIFICATION_CUES: tuple[str, ...] = (
         "classify",
         "categorize",
         "category",
         "sentiment",
         "triage",
         "detect",
         "label",
         "tag",
         "route",
         "intent",
         "priority",
         "grade",
         "moderation",
         "spam",
         "topic"
     ),
     _EXTRACTION_CUES: tuple[str, ...] = (
         "extract",
         "parse",
         "entity",
         "entities",
         "ner",
         "scrape",
         "identify",
         "fields",
         "attributes",
         "metadata",
         "record",
         "invoice",
         "resume",
         "contact"
     ),
     _SUMMARIZATION_CUES: tuple[str, ...] = (
         "summarize",
         "summarise",
         "summary",
         "tldr",
         "condense",
         "digest",
         "abstract",
         "recap",
         "overview",
         "highlights",
         "brief"
     ),
     _GENERATION_CUES: tuple[str, ...] = (
         "generate",
         "create",
         "draft",
         "compose",
         "build",
         "design",
         "construct",
         "produce",
         "format",
         "convert",
         "transform",
         "report",
         "outline",
         "spec",
         "plan"
     ),
     _REASONING_CUES: tuple[str, ...] = (
         "reason",
         "reasoning",
         "analyze",
         "analyse",
         "analysis",
         "evaluate",
         "compare",
         "contrast",
         "prove",
         "deduce",
         "infer",
         "diagnose",
         "debug",
         "synthesize",
         "justify",
         "verify",
         "critique",
         "tradeoff",
         "decision",
         "strategy",
         "solve",
         "logic",
         "math",
         "calculate",
         "multistep",
         "root_cause",
         "contradict",
         "proof",
         "theorem"
     ),
     _DYNAMIC_REASONING_CUES: tuple[str, ...] = (
         "step by step",
         "tradeoff",
         "trade-off",
         "compare",
         "contradict",
         "inconsistent",
         "prove",
         "justify",
         "why",
         "root cause",
         "assuming",
         "however",
         "on the other hand",
         "edge case",
         "counterexample",
         "diagnose",
         "conflict"
     );

impl SchemaComplexity.to_dict -> dict[str, any] {
    return {
        "field_count": self.field_count,
        "required_field_count": self.required_field_count,
        "nesting_depth": self.nesting_depth,
        "has_nested_objects": self.has_nested_objects,
        "has_collections": self.has_collections,
        "has_unions": self.has_unions,
        "enum_count": self.enum_count,
        "complexity_score": round(self.complexity_score, 4)
    };
}

impl TaskProfile.to_dict -> dict[str, any] {
    return {
        "function_name": self.function_name,
        "module_name": self.module_name,
        "func_semstr": self.func_semstr,
        "param_types": dict(self.param_types),
        "param_semstrs": dict(self.param_semstrs),
        "param_count": self.param_count,
        "has_structured_input": self.has_structured_input,
        "return_type_name": self.return_type_name,
        "return_kind": str(self.return_kind),
        "return_semstr": self.return_semstr,
        "enum_cardinality": self.enum_cardinality,
        "schema_complexity": self.schema_complexity.to_dict(),
        "tool_count": self.tool_count,
        "tool_names": list(self.tool_names),
        "has_mtir": self.has_mtir,
        "static_reasoning_score": round(self.static_reasoning_score, 4),
        "static_reasoning_indicators": list(self.static_reasoning_indicators),
        "task_category": str(self.task_category),
        "static_difficulty_score": round(self.static_difficulty_score, 4),
        "input_char_count": self.input_char_count,
        "raw_arg_char_count": self.raw_arg_char_count,
        "estimated_input_tokens": self.estimated_input_tokens,
        "input_structure": str(self.input_structure),
        "input_item_count": self.input_item_count,
        "input_nesting_depth": self.input_nesting_depth,
        "has_media_input": self.has_media_input,
        "conversation_turns": self.conversation_turns,
        "dynamic_reasoning_score": round(self.dynamic_reasoning_score, 4),
        "dynamic_reasoning_indicators": list(self.dynamic_reasoning_indicators),
        "dynamic_complexity_delta": round(self.dynamic_complexity_delta, 4),
        "reasoning_score": round(self.reasoning_score, 4),
        "reasoning_indicators": list(self.reasoning_indicators),
        "include_dynamic": self.include_dynamic
    };
}

impl _tokenize_identifier(name: str) -> list[str] {
    if not name {
        return [];
    }
    spaced = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", name);
    spaced = spaced.replace("_", " ").replace("-", " ");
    return [
        tok.lower()
        for tok in spaced.split()
        if tok
    ];
}

impl _keyword_hits(text: str, keywords: tuple[str, ...]) -> list[str] {
    if not text {
        return [];
    }
    lowered = text.lower();
    tokens = set(re.findall(r"[a-z0-9_]+", lowered));
    hits: list[str] = [];
    for kw in keywords {
        if " " in kw or "-" in kw {
            if kw in lowered {
                hits.append(kw);
            }
        } elif kw in tokens
            or any(
                tok.startswith(kw)
                for tok in tokens
                if len(kw) >= 4
            ) {
            hits.append(kw);
        }
    }
    return hits;
}

impl _classify_return_kind(resp_type: type | None) -> tuple[ReturnTypeKind, int] {
    if resp_type is None or resp_type is type(None) {
        return (ReturnTypeKind.NONE, 0);
    }
    if image_resp_kind(resp_type) {
        return (ReturnTypeKind.IMAGE, 0);
    }
    if resp_type is str {
        return (ReturnTypeKind.STR, 0);
    }
    if resp_type in (bool, int, float) {
        return (ReturnTypeKind.PRIMITIVE, 0);
    }
    if isinstance(resp_type, type) and issubclass(resp_type, Enum) {
        return (ReturnTypeKind.ENUM, len(resp_type.__members__));
    }
    origin = get_origin(resp_type);
    if origin in (Union, UnionType) {
        return (ReturnTypeKind.UNION, 0);
    }
    if origin in (list, dict, set, tuple) {
        return (ReturnTypeKind.COLLECTION, 0);
    }
    if is_record(resp_type) or hasattr(resp_type, "model_fields") {
        return (ReturnTypeKind.OBJECT, 0);
    }
    return (ReturnTypeKind.STR, 0);
}

impl _is_structured_type_info(info: object) -> bool {
    if isinstance(info, ClassInfo) {
        return True;
    }
    if isinstance(info, TypeForm) {
        if info.head in ("list", "dict", "set", "tuple", "Union") {
            return True;
        }
        return any(_is_structured_type_info(a) for a in (info.args or []));
    }
    return False;
}

impl _is_structured_py_type(ty: object) -> bool {
    if ty is None {
        return False;
    }
    origin = get_origin(ty);
    if origin in (list, dict, set, tuple, Union, UnionType) {
        return True;
    }
    if is_record(ty) or hasattr(ty, "model_fields") {
        return True;
    }
    return False;
}

impl _walk_json_schema(schema_node: object, depth: int = 0) -> dict[str, any] {
    stats: dict[str, any] = {
        "field_count": 0,
        "required_field_count": 0,
        "nesting_depth": depth,
        "has_nested_objects": False,
        "has_collections": False,
        "has_unions": False,
        "enum_count": 0
    };
    if not isinstance(schema_node, dict) {
        return stats;
    }
    if "enum" in schema_node and isinstance(schema_node.get("enum"), list) {
        stats["enum_count"] = 1;
    }
    any_of = schema_node.get("anyOf");
    if isinstance(any_of, list) and any_of {
        stats["has_unions"] = True;
        for branch in any_of {
            sub = _walk_json_schema(branch, depth);
            stats["field_count"] += sub["field_count"];
            stats["required_field_count"] += sub["required_field_count"];
            stats["nesting_depth"] = max(stats["nesting_depth"], sub["nesting_depth"]);
            stats["has_nested_objects"] = stats["has_nested_objects"]
                or sub["has_nested_objects"];
            stats["has_collections"] = stats["has_collections"]
                or sub["has_collections"];
            stats["has_unions"] = stats["has_unions"] or sub["has_unions"];
            stats["enum_count"] += sub["enum_count"];
        }
        return stats;
    }
    node_ty = schema_node.get("type");
    if node_ty == "array" {
        stats["has_collections"] = True;
        items = schema_node.get("items");
        if isinstance(items, dict) {
            sub = _walk_json_schema(items, depth + 1);
            stats["field_count"] += sub["field_count"];
            stats["required_field_count"] += sub["required_field_count"];
            stats["nesting_depth"] = max(stats["nesting_depth"], sub["nesting_depth"]);
            stats["has_nested_objects"] = stats["has_nested_objects"]
                or sub["has_nested_objects"];
            stats["has_collections"] = True;
            stats["has_unions"] = stats["has_unions"] or sub["has_unions"];
            stats["enum_count"] += sub["enum_count"];
        }
        return stats;
    }
    if node_ty == "object" {
        props = schema_node.get("properties");
        if isinstance(props, dict) {
            if depth >= 1 {
                stats["has_nested_objects"] = True;
            }
            req = schema_node.get("required");
            req_set = set(req) if isinstance(req, list) else set();
            stats["field_count"] += len(props);
            stats["required_field_count"] += len(req_set);
            for (prop_name, prop_node) in props.items() {
                sub = _walk_json_schema(prop_node, depth + 1);
                stats["field_count"] += sub["field_count"];
                stats["required_field_count"] += sub["required_field_count"];
                stats["nesting_depth"] = max(
                    stats["nesting_depth"], sub["nesting_depth"]
                );
                stats["has_nested_objects"] = stats["has_nested_objects"]
                    or sub["has_nested_objects"];
                stats["has_collections"] = stats["has_collections"]
                    or sub["has_collections"];
                stats["has_unions"] = stats["has_unions"] or sub["has_unions"];
                stats["enum_count"] += sub["enum_count"];
            }
        }
    }
    return stats;
}

impl _walk_semantic_type(
    info: object, depth: int = 0, seen: set[str] | None = None
) -> dict[str, any] {
    stats: dict[str, any] = {
        "field_count": 0,
        "required_field_count": 0,
        "nesting_depth": depth,
        "has_nested_objects": False,
        "has_collections": False,
        "has_unions": False,
        "enum_count": 0
    };
    if info is None {
        return stats;
    }
    visited = set(seen) if seen is not None else set();
    if isinstance(info, EnumInfo) {
        stats["enum_count"] = 1;
        return stats;
    }
    if isinstance(info, ClassInfo) {
        if info.name in visited {
            return stats;
        }
        visited.add(info.name);
        if depth >= 1 {
            stats["has_nested_objects"] = True;
        }
        class_fields = info.fields or [];
        stats["field_count"] += len(class_fields);
        stats["required_field_count"] += len(class_fields);
        for f in class_fields {
            sub = _walk_semantic_type(f.type_info, depth + 1, visited);
            stats["field_count"] += sub["field_count"];
            stats["required_field_count"] += sub["required_field_count"];
            stats["nesting_depth"] = max(stats["nesting_depth"], sub["nesting_depth"]);
            stats["has_nested_objects"] = stats["has_nested_objects"]
                or sub["has_nested_objects"];
            stats["has_collections"] = stats["has_collections"]
                or sub["has_collections"];
            stats["has_unions"] = stats["has_unions"] or sub["has_unions"];
            stats["enum_count"] += sub["enum_count"];
        }
        return stats;
    }
    if isinstance(info, TypeForm) {
        if info.head in ("list", "dict", "set", "tuple") {
            stats["has_collections"] = True;
        } elif info.head == "Union" {
            stats["has_unions"] = True;
        }
        for arg in (info.args or []) {
            sub = _walk_semantic_type(arg, depth + 1, visited);
            stats["field_count"] += sub["field_count"];
            stats["required_field_count"] += sub["required_field_count"];
            stats["nesting_depth"] = max(stats["nesting_depth"], sub["nesting_depth"]);
            stats["has_nested_objects"] = stats["has_nested_objects"]
                or sub["has_nested_objects"];
            stats["has_collections"] = stats["has_collections"]
                or sub["has_collections"];
            stats["has_unions"] = stats["has_unions"] or sub["has_unions"];
            stats["enum_count"] += sub["enum_count"];
        }
    }
    return stats;
}

impl _compute_schema_complexity(
    mt_run: MTRuntime, return_kind: ReturnTypeKind, enum_cardinality: int
) -> SchemaComplexity {
    if return_kind in (ReturnTypeKind.STR, ReturnTypeKind.NONE, ReturnTypeKind.IMAGE) {
        return SchemaComplexity(complexity_score=0.0);
    }
    if return_kind == ReturnTypeKind.PRIMITIVE {
        return SchemaComplexity(nesting_depth=0, complexity_score=0.05);
    }

    stats: dict[str, any] | None = None;
    try {
        rf = mt_run.get_typed_output_schema();
        if isinstance(rf, dict) {
            js = rf.get("json_schema");
            root_schema = js.get("schema") if isinstance(js, dict) else None;
            if isinstance(root_schema, dict) {
                title = root_schema.get("title", "");
                props = root_schema.get("properties");
                if title == "schema_object_wrapper"
                    and isinstance(props, dict)
                    and "schema_object_wrapper" in props {
                    inner = props["schema_object_wrapper"];
                    stats = _walk_json_schema(inner, 0);
                } elif title == "schema_dict_wrapper"
                    and isinstance(props, dict)
                    and "schema_dict_wrapper" in props {
                    inner = props["schema_dict_wrapper"];
                    stats = _walk_json_schema(inner, 0);
                    stats["has_collections"] = True;
                } else {
                    stats = _walk_json_schema(root_schema, 0);
                }
            }
        }
    } except Exception {
        stats = None;
    }

    if stats is None {
        owner = mt_run.mtir;
        ir_info = owner.ir_info if owner else None;
        ret_info = ir_info.return_type if isinstance(ir_info, FunctionInfo) else None;
        if ret_info is not None {
            stats = _walk_semantic_type(ret_info, 0);
        }
    }

    if return_kind == ReturnTypeKind.ENUM {
        ec = (stats or {}).get("enum_count", 1);
        score = min(0.25, 0.08 + 0.01 * min(enum_cardinality, 15));
        return SchemaComplexity(
            field_count=0,
            required_field_count=0,
            nesting_depth=0,
            has_nested_objects=False,
            has_collections=False,
            has_unions=False,
            enum_count=max(1, int(ec)),
            complexity_score=score
        );
    }

    if stats is None {
        return SchemaComplexity(
            field_count=1,
            required_field_count=1,
            nesting_depth=1,
            has_collections=(return_kind == ReturnTypeKind.COLLECTION),
            has_unions=(return_kind == ReturnTypeKind.UNION),
            complexity_score=0.25
        );
    }

    field_count = int(stats.get("field_count", 0));
    req_count = int(stats.get("required_field_count", 0));
    depth = int(stats.get("nesting_depth", 0));
    nested = bool(stats.get("has_nested_objects", False));
    colls = bool(stats.get("has_collections", False));
    unions = bool(stats.get("has_unions", False));
    enums = int(stats.get("enum_count", 0));

    score = (
        0.12
        + min(0.32, 0.04 * field_count)
        + min(0.24, 0.12 * max(0, depth - 1))
        + (0.12 if nested else 0.0)
        + (0.08 if colls else 0.0)
        + (0.12 if unions else 0.0)
        + min(0.08, 0.02 * enums)
    );
    return SchemaComplexity(
        field_count=field_count,
        required_field_count=req_count,
        nesting_depth=depth,
        has_nested_objects=nested,
        has_collections=colls,
        has_unions=unions,
        enum_count=enums,
        complexity_score=min(1.0, score)
    );
}

impl _analyze_runtime_value(
    val: object, depth: int = 0
) -> tuple[int, int, int, bool, list[str]] {
    if as_media_list(val) is not None {
        return (0, 1, depth, True, []);
    }
    if val is None or isinstance(val, (bool, int, float)) {
        return (len(str(val)), 0, depth, False, []);
    }
    if isinstance(val, str) {
        return (len(val), 0, depth, False, [val]);
    }
    if isinstance(val, Enum) {
        return (len(str(val.value)), 0, depth, False, [str(val.value)]);
    }
    if depth >= 6 {
        return (len(str(val)[:256]), 1, depth, False, []);
    }
    if isinstance(val, (list, tuple, set)) {
        char_sum = 0;
        item_sum = len(val);
        max_d = depth + 1;
        has_media = False;
        texts: list[str] = [];
        for elem in val {
            (c, it, d, hm, tx) = _analyze_runtime_value(elem, depth + 1);
            char_sum += c;
            item_sum += it;
            max_d = max(max_d, d);
            has_media = has_media or hm;
            texts.extend(tx);
        }
        return (char_sum, item_sum, max_d, has_media, texts);
    }
    if isinstance(val, dict) {
        char_sum = 0;
        item_sum = len(val);
        max_d = depth + 1;
        has_media = False;
        texts: list[str] = [];
        for (k, v) in val.items() {
            char_sum += len(str(k));
            (c, it, d, hm, tx) = _analyze_runtime_value(v, depth + 1);
            char_sum += c;
            item_sum += it;
            max_d = max(max_d, d);
            has_media = has_media or hm;
            texts.extend(tx);
        }
        return (char_sum, item_sum, max_d, has_media, texts);
    }
    if is_record(val) {
        char_sum = 0;
        item_sum = 0;
        max_d = depth + 1;
        has_media = False;
        texts: list[str] = [];
        for f in fields(val) {
            if f.name.startswith("_") {
                continue;
            }
            item_sum += 1;
            try {
                fval = getattr(val, f.name);
                (c, it, d, hm, tx) = _analyze_runtime_value(fval, depth + 1);
                char_sum += len(f.name) + c;
                item_sum += it;
                max_d = max(max_d, d);
                has_media = has_media or hm;
                texts.extend(tx);
            } except Exception {}
        }
        return (char_sum, item_sum, max_d, has_media, texts);
    }
    s = str(val);
    return (len(s), 0, depth, False, [s]);
}

impl _extract_non_system_text(messages: list[any]) -> tuple[str, int, bool] {
    parts: list[str] = [];
    non_sys_count = 0;
    has_media = False;
    for msg in messages {
        role = msg.get("role") if isinstance(msg, dict) else msg?.role;
        role_str = str(role.value if isinstance(role, Enum) else role or "").lower();
        if role_str == "system" {
            continue;
        }
        non_sys_count += 1;
        content = msg.get("content") if isinstance(msg, dict) else msg?.content;
        if isinstance(content, str) {
            parts.append(content);
        } elif isinstance(content, list) {
            for block in content {
                if isinstance(block, dict) {
                    btype = str(block.get("type", ""));
                    if btype == "text" {
                        parts.append(str(block.get("text", "")));
                    } else {
                        has_media = True;
                    }
                } elif hasattr(block, "text") {
                    parts.append(str(getattr(block, "text", "")));
                } else {
                    has_media = True;
                }
            }
        }
    }
    prior_turns = max(0, non_sys_count - 1);
    return ("\n".join(parts), prior_turns, has_media);
}

impl _categorize_task(
    return_kind: ReturnTypeKind,
    resp_type: type | None,
    schema_complexity: SchemaComplexity,
    tool_count: int,
    static_text: str,
    static_reasoning_score: float
) -> TaskCategory {
    cls_hits = len(_keyword_hits(static_text, _CLASSIFICATION_CUES));
    ext_hits = len(_keyword_hits(static_text, _EXTRACTION_CUES));
    sum_hits = len(_keyword_hits(static_text, _SUMMARIZATION_CUES));
    gen_hits = len(_keyword_hits(static_text, _GENERATION_CUES));
    rsn_hits = len(_keyword_hits(static_text, _REASONING_CUES));

    if tool_count > 0 {
        return TaskCategory.COMPLEX_REASONING;
    }
    if static_reasoning_score >= 0.45
        and rsn_hits >= max(cls_hits, ext_hits, sum_hits) {
        return TaskCategory.COMPLEX_REASONING;
    }
    if cls_hits > 0
        and return_kind
            in (ReturnTypeKind.ENUM, ReturnTypeKind.PRIMITIVE, ReturnTypeKind.STR)
        and schema_complexity.field_count <= 2 {
        return TaskCategory.CLASSIFICATION;
    }
    if return_kind == ReturnTypeKind.ENUM {
        return TaskCategory.CLASSIFICATION;
    }
    if resp_type is bool and rsn_hits == 0 and ext_hits == 0 {
        return TaskCategory.CLASSIFICATION;
    }
    if sum_hits > 0
        and return_kind in (ReturnTypeKind.STR, ReturnTypeKind.OBJECT)
        and schema_complexity.nesting_depth <= 1 {
        return TaskCategory.SUMMARIZATION;
    }
    if ext_hits > 0
        and return_kind
            in (
                ReturnTypeKind.OBJECT,
                ReturnTypeKind.COLLECTION,
                ReturnTypeKind.PRIMITIVE,
                ReturnTypeKind.ENUM
            ) {
        return TaskCategory.EXTRACTION;
    }
    if gen_hits > 0
        or return_kind
            in (
                ReturnTypeKind.OBJECT,
                ReturnTypeKind.COLLECTION,
                ReturnTypeKind.UNION
            ) {
        if rsn_hits > gen_hits and static_reasoning_score >= 0.4 {
            return TaskCategory.COMPLEX_REASONING;
        }
        return TaskCategory.STRUCTURED_GENERATION;
    }
    if rsn_hits > 0 or static_reasoning_score >= 0.35 {
        return TaskCategory.COMPLEX_REASONING;
    }
    return TaskCategory.GENERAL;
}

impl profile_operation(mt_run: MTRuntime, include_dynamic: bool = True) -> TaskProfile {
    mtir = mt_run.mtir;
    caller = mtir.caller if mtir else None;
    ir_info = mtir.ir_info if mtir else None;
    fn_info = ir_info if isinstance(ir_info, FunctionInfo) else None;

    fn_name = (
        fn_info.name
            if fn_info and fn_info.name
            else (getattr(caller, "__name__", "unknown") if caller else "unknown")
    );
    mod_name = getattr(caller, "__module__", "") if caller else "";

    func_sem = "";
    if fn_info and fn_info.semstr {
        func_sem = fn_info.semstr;
    } elif caller is not None {
        caller_any: any = caller;
        func_sem = str(caller_any?._jac_semstr or caller_any?.__doc__ or "");
    }

    param_types: dict[str, str] = {};
    param_semstrs: dict[str, str] = {};
    has_structured_input = False;

    if fn_info is not None and fn_info.params is not None {
        for p in fn_info.params {
            param_types[p.name] = type_to_str(p.type_info)
                if p.type_info is not None
                else "any";
            if p.semstr {
                param_semstrs[p.name] = p.semstr;
            }
            if _is_structured_type_info(p.type_info) {
                has_structured_input = True;
            }
        }
    }

    if caller is not None {
        try {
            hints = get_type_hints(caller);
        } except Exception {
            hints = {};
        }
        try {
            sig_params = list(inspect.signature(caller).parameters.keys());
        } except Exception {
            sig_params = [];
        }
        caller_any: any = caller;
        raw_inner = caller_any?._jac_semstr_inner;
        inner_sems: dict[str, str] = raw_inner if isinstance(raw_inner, dict) else {};
        for pname in sig_params {
            if pname not in param_types {
                pty = hints.get(pname);
                param_types[pname] = type_display_name(pty)
                    if pty is not None
                    else "any";
            }
            if pname in hints and _is_structured_py_type(hints[pname]) {
                has_structured_input = True;
            }
            if pname not in param_semstrs and pname in inner_sems {
                param_semstrs[pname] = str(inner_sems[pname]);
            }
        }
    }

    resp_type = mt_run.resp_type;
    if resp_type is None and caller is not None {
        try {
            resp_type = get_type_hints(caller).get("return");
        } except Exception {}
    }
    (return_kind, enum_cardinality) = _classify_return_kind(resp_type);
    return_type_name = type_display_name(resp_type);
    if return_type_name == "None" and fn_info and fn_info.return_type is not None {
        return_type_name = type_to_str(fn_info.return_type);
    }

    return_sem = "";
    if fn_info
        and isinstance(fn_info.return_type, (ClassInfo, EnumInfo))
        and fn_info.return_type.semstr {
        return_sem = fn_info.return_type.semstr;
    } elif resp_type is not None {
        return_sem = str(resp_type?._jac_semstr or resp_type?.__doc__ or "");
    }

    schema_complexity = _compute_schema_complexity(
        mt_run, return_kind, enum_cardinality
    );

    non_finish_tools = [
        t
        for t in (mt_run.tools or [])
        if not t.is_finish_tool()
    ];
    tool_names = [t.get_name() for t in non_finish_tools];
    tool_count = len(tool_names);

    fn_words = " ".join(_tokenize_identifier(fn_name));
    static_text = " ".join(
        [
            fn_words,
            func_sem,
            " ".join(param_semstrs.values()),
            return_sem,
            " ".join(tool_names)
        ]
    ).strip();

    static_indicators: list[str] = [];
    static_rsn = 0.0;

    rsn_kw_hits = _keyword_hits(static_text, _REASONING_CUES);
    if rsn_kw_hits {
        static_indicators.append(f"reasoning_keywords:{','.join(rsn_kw_hits[:4])}");
        static_rsn += min(0.5, 0.22 * len(rsn_kw_hits));
    }
    if tool_count > 0 {
        static_indicators.append(f"tools:{tool_count}");
        static_rsn += min(0.45, 0.25 + 0.08 * (tool_count - 1));
    }
    if mt_run.call_params.get("reasoning_effort")
        or mt_run.call_params.get("thinking") {
        static_indicators.append("explicit_reasoning_params");
        static_rsn += 0.35;
    }
    if schema_complexity.nesting_depth >= 2 or schema_complexity.has_unions {
        static_indicators.append("complex_output_schema");
        static_rsn += 0.15;
    }
    if len(param_types) >= 3 or has_structured_input {
        static_indicators.append("multi_or_structured_inputs");
        static_rsn += 0.10;
    }
    static_rsn = min(1.0, static_rsn);

    task_category = _categorize_task(
        return_kind, resp_type, schema_complexity, tool_count, static_text, static_rsn
    );

    base_prior = {
        TaskCategory.CLASSIFICATION: 0.14,
        TaskCategory.EXTRACTION: 0.24,
        TaskCategory.SUMMARIZATION: 0.30,
        TaskCategory.GENERAL: 0.34,
        TaskCategory.STRUCTURED_GENERATION: 0.48,
        TaskCategory.COMPLEX_REASONING: 0.72
    }.get(
        task_category, 0.34
    );

    static_difficulty = min(
        1.0,
        base_prior
            + 0.32 * schema_complexity.complexity_score
            + 0.22 * static_rsn
            + (0.15 if tool_count > 0 else 0.0)
    );

    input_char_count = 0;
    raw_arg_char_count = 0;
    estimated_input_tokens = 0;
    input_structure = InputStructure.SHORT_SCALAR;
    input_item_count = 0;
    input_nesting_depth = 0;
    has_media_input = False;
    conversation_turns = 0;
    dynamic_indicators: list[str] = [];
    dynamic_rsn = 0.0;
    dynamic_delta = 0.0;

    if include_dynamic {
        (msg_text, prior_turns, msg_media) = _extract_non_system_text(mt_run.messages);
        conversation_turns = prior_turns;
        has_media_input = msg_media;

        arg_texts: list[str] = [];
        if mtir and mtir.args {
            for (_k, aval) in mtir.args.items() {
                (ac, ait, ad, ahm, atx) = _analyze_runtime_value(aval, 0);
                raw_arg_char_count += ac;
                input_item_count += ait;
                input_nesting_depth = max(input_nesting_depth, ad);
                has_media_input = has_media_input or ahm;
                arg_texts.extend(atx);
            }
        }
        input_char_count = max(len(msg_text), raw_arg_char_count);
        estimated_input_tokens = (
            max(1, input_char_count // _CHARS_PER_TOKEN_EST)
                if input_char_count > 0
                else 0
        );

        if has_media_input {
            input_structure = InputStructure.MULTIMODAL;
        } elif conversation_turns >= 2 {
            input_structure = InputStructure.MULTI_TURN;
        } elif has_structured_input or input_nesting_depth >= 2 {
            input_structure = InputStructure.STRUCTURED_OBJECT;
        } elif input_item_count >= 3 {
            input_structure = InputStructure.COLLECTION;
        } elif estimated_input_tokens >= 300 {
            input_structure = InputStructure.LONG_TEXT;
        } else {
            input_structure = InputStructure.SHORT_SCALAR;
        }

        combined_input_text = "\n".join(arg_texts) if arg_texts else msg_text;
        dyn_hits = _keyword_hits(combined_input_text, _DYNAMIC_REASONING_CUES);
        if dyn_hits {
            dynamic_indicators.append(f"input_reasoning_cues:{','.join(dyn_hits[:4])}");
            dynamic_rsn += min(0.55, 0.22 * len(dyn_hits));
        }
        q_marks = combined_input_text.count("?");
        if q_marks >= 2 {
            dynamic_indicators.append(f"multi_question:{q_marks}");
            dynamic_rsn += 0.20;
        }
        if combined_input_text.count("\n") >= 8 and raw_arg_char_count >= 600 {
            dynamic_indicators.append("multi_clause_input");
            dynamic_rsn += 0.15;
        }
        if input_nesting_depth >= 3 or input_item_count >= 15 {
            dynamic_indicators.append("complex_input_structure");
            dynamic_rsn += 0.15;
        }
        if has_media_input {
            dynamic_indicators.append("multimodal_input");
        }
        if conversation_turns >= 3 {
            dynamic_indicators.append(f"multi_turn:{conversation_turns}");
            dynamic_rsn += 0.15;
        }
        dynamic_rsn = min(1.0, dynamic_rsn);
        dynamic_delta = min(
            0.65,
            0.35 * dynamic_rsn
                + (0.18 if has_media_input else 0.0)
                + (0.12 if input_nesting_depth >= 3 or input_item_count >= 15 else 0.0)
        );
    }

    combined_indicators = list(static_indicators);
    for ind in dynamic_indicators {
        if ind not in combined_indicators {
            combined_indicators.append(ind);
        }
    }
    combined_rsn = min(
        1.0, static_rsn + (0.5 * dynamic_rsn if include_dynamic else 0.0)
    );

    return TaskProfile(
        function_name=fn_name,
        module_name=mod_name,
        func_semstr=func_sem,
        param_types=param_types,
        param_semstrs=param_semstrs,
        param_count=len(param_types),
        has_structured_input=has_structured_input,
        return_type_name=return_type_name,
        return_kind=return_kind,
        return_semstr=return_sem,
        enum_cardinality=enum_cardinality,
        schema_complexity=schema_complexity,
        tool_count=tool_count,
        tool_names=tool_names,
        has_mtir=(fn_info is not None),
        static_reasoning_score=static_rsn,
        static_reasoning_indicators=static_indicators,
        task_category=task_category,
        static_difficulty_score=static_difficulty,
        input_char_count=input_char_count,
        raw_arg_char_count=raw_arg_char_count,
        estimated_input_tokens=estimated_input_tokens,
        input_structure=input_structure,
        input_item_count=input_item_count,
        input_nesting_depth=input_nesting_depth,
        has_media_input=has_media_input,
        conversation_turns=conversation_turns,
        dynamic_reasoning_score=dynamic_rsn,
        dynamic_reasoning_indicators=dynamic_indicators,
        dynamic_complexity_delta=dynamic_delta,
        reasoning_score=combined_rsn,
        reasoning_indicators=combined_indicators,
        include_dynamic=include_dynamic
    );
}
