import re
#!/usr/bin/env python3
"""
Noodle Lang::Parser (NEW) - parser_new.py
Copyright © 2025 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

New parser implementation based on COMPILER_BUILD_GUIDE.md
- No infinite loops
- Proper error recovery
- Token consumption on all paths
"""

from typing import Optional, Any, Union
from dataclasses import dataclass
from enum import Enum

from .lexer import NoodleLexer, Token, TokenType
from .errors import (
    SourceLocation,
    ParserError,
    ErrorCode,
    ErrorReporter,
    unexpected_token_error,
    expected_identifier_error,
    build_source_context,
    ErrorSuggestion,
    find_similar_keywords,
    NoodleError
)


# Legacy compatibility - wrap ParserError as CompilationError
class CompilationError(ParserError):
    """Legacy compatibility wrapper for ParserError"""
    pass


class NodeType(Enum):
    """AST node types"""
    PROGRAM = "program"
    LET_STATEMENT = "let_statement"
    ASSIGNMENT_STATEMENT = "assignment_statement"  # NEW
    FUNCTION_DEFINITION = "function_definition"
    AWAIT_EXPRESSION = "await_expression"  # internal-ref: await expr
    IF_STATEMENT = "if_statement"
    FOR_STATEMENT = "for_statement"
    WHILE_STATEMENT = "while_statement"
    LOOP_STATEMENT = "loop_statement"  # Infinite loop: loop { body }
    BREAK_STATEMENT = "break_statement"
    CONTINUE_STATEMENT = "continue_statement"
    RAISE_STATEMENT = "raise_statement"
    TRY_STATEMENT = "try_statement"
    MATCH_STATEMENT = "match_statement"
    RETURN_STATEMENT = "return_statement"
    IMPORT_STATEMENT = "import_statement"
    FOREIGN_IMPORT_STATEMENT = "foreign_import_statement"  # Multi-language imports
    CLASS_DEFINITION = "class_definition"
    EXPRESSION_STATEMENT = "expression_statement"
    EXTERN_FN_DECLARATION = "extern_fn_declaration"  # FFI
    EXTERN_STRUCT_DECLARATION = "extern_struct_declaration"  # External struct
    EXTERN_CALL_DELEGATE = "extern_call_delegate"  # extern "name" in fn body

    # Struct support
    STRUCT_DEFINITION = "struct_definition"
    STRUCT_INSTANTIATION = "struct_instantiation"
    FIELD_ACCESS = "field_access"
    FIELD_ASSIGNMENT = "field_assignment"

    # Enum support
    ENUM_DEFINITION = "enum_definition"
    ENUM_VARIANT = "enum_variant"

    # Impl block support
    IMPL_BLOCK = "impl_block"

    # Trait support (Phase 1)
    TRAIT_DEFINITION = "trait_definition"
    TRAIT_IMPL = "trait_impl"

    BINARY_EXPRESSION = "binary_expression"
    UNARY_EXPRESSION = "unary_expression"
    CAST_EXPRESSION = "cast_expression"  # expr as Type
    FUNCTION_CALL = "function_call"
    IDENTIFIER = "identifier"
    NUMBER_LITERAL = "number_literal"
    STRING_LITERAL = "string_literal"
    BOOLEAN_LITERAL = "boolean_literal"
    NONE_LITERAL = "none_literal"
    ARRAY_LITERAL = "array_literal"
    DICT_LITERAL = "dict_literal"
    OBJECT_LITERAL = "object_literal"
    ARRAY_INDEX = "array_index"  # NEW: arr[index]

    TERNARY_EXPRESSION = "ternary_expression"  # expr ? a : b

    # AI/Model operations (NEW! - Phase 2 Step 10)
    INFER_EXPRESSION = "infer_expression"    # infer(model, input)
    TRAIN_EXPRESSION = "train_expression"    # train(model, data, epochs=10)


@dataclass
class ASTNode:
    """Base AST node class"""
    type: NodeType
    location: SourceLocation

    def to_dict(self) -> dict[str, Any]:
        """Convert node to dictionary representation"""
        result = {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            }
        }

        # Add node-specific fields
        for field_name, field_value in self.__dict__.items():
            if field_name not in ['type', 'location']:
                if isinstance(field_value, ASTNode):
                    result[field_name] = field_value.to_dict()
                elif isinstance(field_value, list):
                    result[field_name] = [item.to_dict() if isinstance(item, ASTNode) else item for item in field_value]
                else:
                    result[field_name] = field_value

        return result


@dataclass
class ProgramNode(ASTNode):
    """Program AST node"""
    statements: list[ASTNode]

    def __init__(self, statements: list[ASTNode], location: SourceLocation):
        self.type = NodeType.PROGRAM
        self.location = location
        self.statements = statements


@dataclass
class LetStatementNode(ASTNode):
    """Let statement AST node"""
    name: str
    type_annotation: Optional[str]
    initializer: Optional[ASTNode]
    mutable: bool = False

    def __init__(self, name: str, type_annotation: Optional[str], initializer: Optional[ASTNode], location: SourceLocation, mutable: bool = False):
        self.type = NodeType.LET_STATEMENT
        self.location = location
        self.name = name
        self.type_annotation = type_annotation
        self.initializer = initializer
        self.mutable = mutable

    @property
    def value(self):
        """Backward-compat alias for initializer."""
        return self.initializer

    @value.setter
    def value(self, val):
        self.initializer = val


@dataclass
class ParameterNode:
    """Function parameter"""
    name: str
    type_annotation: Optional[str]
    location: SourceLocation
    default_value: Optional[ASTNode] = None


@dataclass
class FunctionDefinitionNode(ASTNode):
    """Function definition AST node
    
    When defined inside an `impl TypeName { ... }` block, `impl_target` is set
    to the struct/type name so the NIR converter can produce mangled names
    like @TypeName_method.
    """
    name: str
    parameters: list[ParameterNode]
    return_type: Optional[str]
    body: list[ASTNode]
    impl_target: Optional[str]  # Set when defined inside `impl TypeName { ... }`
    generic_params: Optional[str]  # e.g. "<T: Drawable>"
    trait_bounds: Optional[dict]   # e.g. {"T": ["Drawable"]}
    is_async: bool = False  # internal-ref: 'async fn' modifier

    is_pub: bool = False  # internal-ref: pub visibility (fase 1)
    is_crate: bool = False  # internal-ref: pub(crate) — crate-scope (fn-only)

    def __init__(self, name: str, parameters: list[ParameterNode], return_type: Optional[str], body: list[ASTNode], location: SourceLocation, impl_target: Optional[str] = None, generic_params: Optional[str] = None, trait_bounds: Optional[dict] = None, is_pub: bool = False):
        self.type = NodeType.FUNCTION_DEFINITION
        self.location = location
        self.name = name
        self.parameters = parameters
        self.return_type = return_type
        self.body = body
        self.impl_target = impl_target
        self.generic_params = generic_params
        self.trait_bounds = trait_bounds
        self.is_pub = is_pub


class ExportListNode(ASTNode):
    """NOO-3455: `export a, b, c;` (Python/JS-port). Na parse(): namen zijn pub,
    node verwijderd uit het programma."""
    name: str
    names: list

    def __init__(self, names: list, location):
        self.type = NodeType.PROGRAM
        self.location = location
        self.name = '__export_list__'
        self.names = names


@dataclass
class IfStatementNode(ASTNode):
    """If statement AST node"""
    condition: ASTNode
    then_branch: list[ASTNode]
    else_branch: Union[ASTNode, list[ASTNode], None]

    def __init__(self, condition: ASTNode, then_branch: list[ASTNode], else_branch: Union[ASTNode, list[ASTNode], None], location: SourceLocation):
        self.type = NodeType.IF_STATEMENT
        self.location = location
        self.condition = condition
        self.then_branch = then_branch
        self.else_branch = else_branch


@dataclass
class PubUseNode(ASTNode):
    """internal-ref: `pub use naam` — her-export van een pub(crate)-fn naar
    gebruikerscode (init.nc-patroon). De converter registreert de naam als
    crate-herexport; de call-check laat die naam dan door vanuit main."""
    name: str

    def __init__(self, name: str, location: SourceLocation):
        self.type = NodeType.IDENTIFIER  # neutrale node-klasse
        self.location = location
        self.name = name
        self.is_pub = True  # na 'pub use'-parse gezet door de pub-tak


@dataclass
class ForStatementNode(ASTNode):
    """C-style for statement: for (initializer; condition; update) { body }"""
    initializer: Optional[ASTNode]  # e.g., LetStatement "i: int = 0"
    condition: Optional[ASTNode]    # e.g., BinaryExpression "i < 10"
    update: Optional[ASTNode]       # e.g., BinaryExpression "i = i + 1"
    body: list[ASTNode]             # Loop body statements

    def __init__(self, initializer: Optional[ASTNode], condition: Optional[ASTNode],
                 update: Optional[ASTNode], body: list[ASTNode], location: SourceLocation):
        self.type = NodeType.FOR_STATEMENT
        self.location = location
        self.initializer = initializer
        self.condition = condition
        self.update = update
        self.body = body


@dataclass
class ForInStatementNode(ASTNode):
    """Python-style for-in statement: for item in items { body }
    
    This is syntactic sugar that desugars to:
        let __iter = items.__iter__()
        while True {
            let __next = __iter.__next__()
            if __next.is_none() { break }
            let item = __next.unwrap()
            // body
        }
    """
    var_name: str              # Loop variable name (e.g., "item")
    iterable: ASTNode          # Expression to iterate over (e.g., "items")
    body: list[ASTNode]        # Loop body statements

    def __init__(self, var_name: str, iterable: ASTNode, body: list[ASTNode], location: SourceLocation):
        self.type = NodeType.FOR_STATEMENT  # Reuse FOR_STATEMENT type
        self.location = location
        self.var_name = var_name
        self.iterable = iterable
        self.body = body


@dataclass
class WhileStatementNode(ASTNode):
    """While statement AST node"""
    condition: ASTNode
    body: list[ASTNode]

    def __init__(self, condition: ASTNode, body: list[ASTNode], location: SourceLocation):
        self.type = NodeType.WHILE_STATEMENT
        self.location = location
        self.condition = condition
        self.body = body


@dataclass
class LoopStatementNode(ASTNode):
    """Loop statement - infinite loop: loop { body }
    
    Desugars to: while true { body }
    """
    body: list[ASTNode]

    def __init__(self, body: list[ASTNode], location: SourceLocation):
        self.type = NodeType.LOOP_STATEMENT
        self.location = location
        self.body = body


@dataclass
class BreakStatementNode(ASTNode):
    """Break statement - exit from loop"""

    def __init__(self, location: SourceLocation):
        self.type = NodeType.BREAK_STATEMENT
        self.location = location


@dataclass
class ContinueStatementNode(ASTNode):
    """Continue statement - skip to next iteration"""

    def __init__(self, location: SourceLocation):
        self.type = NodeType.CONTINUE_STATEMENT
        self.location = location


@dataclass
class RaiseStatementNode(ASTNode):
    """Raise statement - throw an exception/abort with message.
    raise "error message"
    raise "error message", code
    """
    message: ASTNode  # Expression (typically string literal)
    code: ASTNode     # Optional error code (int64), or None

    def __init__(self, message: ASTNode, code: Optional[ASTNode], location: SourceLocation):
        self.type = NodeType.RAISE_STATEMENT
        self.message = message
        self.code = code
        self.location = location


@dataclass
class TryStatementNode(ASTNode):
    """Try/catch statement for exception handling.
    try { ... } catch { handler_body }
    """
    try_body: list
    catch_body: list

    def __init__(self, try_body: list, catch_body: list, location: SourceLocation):
        self.type = NodeType.TRY_STATEMENT
        self.try_body = try_body
        self.catch_body = catch_body
        self.location = location


@dataclass
class MatchCase:
    """One case clause in a match statement."""
    value: Any          # The match value expression (int, str) or None for default
    is_default: bool    # True for `case _` (default/wildcard)
    body: list          # List of statements


@dataclass
class MatchStatementNode(ASTNode):
    """Match statement — pattern matching on int64 or string.

    match value {
        case 1 { ... }
        case 2 { ... }
        case _ { ... }
    }
    """
    expr: Any               # The expression to match
    cases: list             # List of MatchCase objects

    def __init__(self, expr: Any, cases: list, location: SourceLocation):
        self.type = NodeType.MATCH_STATEMENT
        self.expr = expr
        self.cases = cases
        self.location = location


@dataclass
class ReturnStatementNode(ASTNode):
    """Return statement AST node"""
    value: Optional[ASTNode]

    def __init__(self, value: Optional[ASTNode], location: SourceLocation):
        self.type = NodeType.RETURN_STATEMENT
        self.location = location
        self.value = value


@dataclass
class ImportStatementNode(ASTNode):
    """Import statement AST node"""
    module: str
    alias: Optional[str]

    def __init__(self, module: str, alias: Optional[str], location: SourceLocation):
        self.type = NodeType.IMPORT_STATEMENT
        self.location = location
        self.module = module
        self.alias = alias


@dataclass
class ForeignImportStatementNode(ASTNode):
    """Foreign import statement AST node for multi-language support
    
    Example:
        foreign python "utils.py" as py_utils
        foreign js "lib.js" as js_lib
    """
    language: str  # python, js, rust, go, c, etc.
    module_path: str  # Path to the foreign module
    alias: str  # Namespace alias for accessing foreign functions
    
    def __init__(self, language: str, module_path: str, alias: str, location: SourceLocation):
        self.type = NodeType.FOREIGN_IMPORT_STATEMENT
        self.location = location
        self.language = language
        self.module_path = module_path
        self.alias = alias


@dataclass
class ClassDefinitionNode(ASTNode):
    """Class definition AST node"""
    name: str
    superclass: Optional[str]
    members: list[ASTNode]

    def __init__(self, name: str, superclass: Optional[str], members: list[ASTNode], location: SourceLocation):
        self.type = NodeType.CLASS_DEFINITION
        self.location = location
        self.name = name
        self.superclass = superclass
        self.members = members


@dataclass
class ExternFnDeclarationNode(ASTNode):
    """Extern function declaration AST node for FFI"""
    name: str
    parameters: list[ParameterNode]
    return_type: Optional[str]
    is_variadic: bool  # Has ... parameter

    def __init__(self, name: str, parameters: list[ParameterNode], return_type: Optional[str], is_variadic: bool, location: SourceLocation):
        self.type = NodeType.EXTERN_FN_DECLARATION
        self.location = location
        self.name = name
        self.parameters = parameters
        self.return_type = return_type
        self.is_variadic = is_variadic


class ExternStructDeclarationNode(ASTNode):
    """Extern struct declaration: extern struct Name { field: Type, ... }"""
    def __init__(self, name: str, fields: list, location: SourceLocation):
        self.type = NodeType.EXTERN_STRUCT_DECLARATION
        self.location = location
        self.name = name
        self.fields = fields  # list of (name, type_str) tuples


class ExternCallDelegateNode(ASTNode):
    """Extern call delegate: extern \"function_name\" inside fn body"""
    def __init__(self, callee: str, location: SourceLocation):
        self.type = NodeType.EXTERN_CALL_DELEGATE
        self.location = location
        self.callee = callee


@dataclass
class ExpressionStatementNode(ASTNode):
    """Expression statement AST node"""
    expression: ASTNode

    def __init__(self, expression: ASTNode, location: SourceLocation):
        self.type = NodeType.EXPRESSION_STATEMENT
        self.location = location
        self.expression = expression


@dataclass
class AssignmentStatementNode(ASTNode):
    """Assignment statement AST node (for variable reassignment without 'let')"""
    target: str  # Variable name
    value: ASTNode  # Expression to assign

    def __init__(self, target: str, value: ASTNode, location: SourceLocation):
        self.type = NodeType.ASSIGNMENT_STATEMENT
        self.location = location
        self.target = target
        self.value = value


@dataclass
class BinaryExpressionNode(ASTNode):
    """Binary expression AST node"""
    operator: str
    left: ASTNode
    right: ASTNode

    def __init__(self, operator: str, left: ASTNode, right: ASTNode, location: SourceLocation):
        self.type = NodeType.BINARY_EXPRESSION
        self.location = location
        self.operator = operator
        self.left = left
        self.right = right


@dataclass
class UnaryExpressionNode(ASTNode):
    """Unary expression AST node"""
    operator: str
    operand: ASTNode

    def __init__(self, operator: str, operand: ASTNode, location: SourceLocation):
        self.type = NodeType.UNARY_EXPRESSION
        self.location = location
        self.operator = operator
        self.operand = operand


@dataclass
class AwaitExpressionNode(ASTNode):
    """Await expression AST node: await expr

    internal-ref (scope A: async fn + await alleen). De parser produceert dit
    node-type; de codegen/desugar-stage lowert het naar async_runtime-calls.
    async with en actor-berichten zijn EXPLICITIJK niet in scope
    (internal-ref besluit: eerlijk gelabeld 'concept - niet geimplementeerd').
    """
    operand: ASTNode

    def __init__(self, operand: ASTNode, location: SourceLocation):
        self.type = NodeType.AWAIT_EXPRESSION
        self.location = location
        self.operand = operand


def desugar_await_to_runtime_call(node: AwaitExpressionNode) -> "FunctionCallNode":
    """internal-ref parser-desugar: await expr -> async_runtime.aanroep.

    Produceert FunctionCallNode naar `async_future_await(future_id, task_id)`
    (async_runtime.nc:549); task_id komt uit `async_task_self()` (internal-ref,
    async_runtime.nc: AsyncEventLoop.current_task_id, gezet in
    async_execute_task_step). De parser past deze desugar direct toe bij het
    parsen van `await` (_parse_primary), zodat de AST de runtime-call bevat.
    async with en actor-berichten zijn EXPLICITIEK niet in scope
    (internal-ref besluit: eerlijk gelabeld 'concept - niet geimplementeerd').
    """
    return FunctionCallNode(
        callee=IdentifierNode("async_future_await", node.location),
        arguments=[
            node.operand,
            FunctionCallNode(
                callee=IdentifierNode("async_task_self", node.location),
                arguments=[],
                location=node.location,
            ),
        ],
        location=node.location,
    )


@dataclass
class CastExpressionNode(ASTNode):
    """Cast expression AST node: expr as Type
    
    Used for type casting, especially pointer type casting:
    - ptr as *i32  (cast to i32 pointer)
    - *ptr as i64  (dereference and cast to i64)
    - value as f64 (cast integer to float)
    """
    operand: ASTNode
    target_type: str

    def __init__(self, operand: ASTNode, target_type: str, location: SourceLocation):
        self.type = NodeType.CAST_EXPRESSION
        self.location = location
        self.operand = operand
        self.target_type = target_type


@dataclass
class FunctionCallNode(ASTNode):
    """Function call AST node"""
    callee: ASTNode
    arguments: list[ASTNode]

    def __init__(self, callee: ASTNode, arguments: list[ASTNode], location: SourceLocation):
        self.type = NodeType.FUNCTION_CALL
        self.location = location
        self.callee = callee
        self.arguments = arguments


@dataclass
class KeywordArgNode(ASTNode):
    """NOO-3455: keyword-argument in een call: `f(value, compact: true)`.
    Tussenknooppunt: call_args.expand_call_arguments (AST-pass in
    parse_source_new) her schrijft dit naar een positionele argumentlijst
    op basis van de parameterlijst van de aangeroepen functie."""
    name: str
    value: ASTNode

    def __init__(self, name: str, value: ASTNode, location: SourceLocation):
        self.type = NodeType.FUNCTION_CALL
        self.location = location
        self.name = name
        self.value = value


@dataclass
class IdentifierNode(ASTNode):
    """Identifier AST node"""
    name: str

    def __init__(self, name: str, location: SourceLocation):
        self.type = NodeType.IDENTIFIER
        self.location = location
        self.name = name


@dataclass
class NumberLiteralNode(ASTNode):
    """Number literal AST node"""
    value: Union[int, float]

    def __init__(self, value: Union[int, float], location: SourceLocation):
        self.type = NodeType.NUMBER_LITERAL
        self.location = location
        self.value = value


@dataclass

class DictLiteralNode(ASTNode):
    """Dict/map literal: {key: value, ...}"""
    def __init__(self, entries: list, location):
        self.type = NodeType.DICT_LITERAL
        self.location = location
        self.entries = entries

class StringLiteralNode(ASTNode):
    """String literal AST node"""
    value: str

    def __init__(self, value: str, location: SourceLocation):
        self.type = NodeType.STRING_LITERAL
        self.location = location
        self.value = value


@dataclass
class BooleanLiteralNode(ASTNode):
    """Boolean literal AST node"""
    value: bool

    def __init__(self, value: bool, location: SourceLocation):
        self.type = NodeType.BOOLEAN_LITERAL
        self.location = location
        self.value = value


@dataclass
class NoneLiteralNode(ASTNode):
    """None literal AST node"""
    def __init__(self, location: SourceLocation):
        self.type = NodeType.NONE_LITERAL
        self.location = location


@dataclass
class ArrayLiteralNode(ASTNode):
    """Array literal AST node"""
    elements: list[ASTNode]

    def __init__(self, elements: list[ASTNode], location: SourceLocation):
        self.type = NodeType.ARRAY_LITERAL
        self.location = location
        self.elements = elements


@dataclass
class InferExpressionNode(ASTNode):
    """Infer expression AST node: infer(model, input)"""
    model: ASTNode
    input_data: ASTNode

    def __init__(self, model: ASTNode, input_data: ASTNode, location: SourceLocation):
        self.type = NodeType.INFER_EXPRESSION
        self.location = location
        self.model = model
        self.input_data = input_data


@dataclass
class TrainExpressionNode(ASTNode):
    """Train expression AST node: train(model, data, epochs=10)"""
    model: ASTNode
    data: ASTNode
    epochs: Optional[ASTNode]
    learning_rate: Optional[ASTNode]

    def __init__(self, model: ASTNode, data: ASTNode, epochs: Optional[ASTNode], learning_rate: Optional[ASTNode], location: SourceLocation):
        self.type = NodeType.TRAIN_EXPRESSION
        self.location = location
        self.model = model
        self.data = data
        self.epochs = epochs
        self.learning_rate = learning_rate


@dataclass
class ObjectLiteralNode(ASTNode):
    """Object literal AST node"""
    properties: dict[str, ASTNode]

    def __init__(self, properties: dict[str, ASTNode], location: SourceLocation):
        self.type = NodeType.OBJECT_LITERAL
        self.location = location
        self.properties = properties


@dataclass
class StructFieldNode:
    """Struct field definition"""
    name: str
    type_annotation: Optional[str]
    location: SourceLocation
    is_priv: bool = False  # internal-ref: private field (module-level privacy)

    def __init__(self, name: str, type_annotation: Optional[str], location: SourceLocation, is_priv: bool = False):
        self.name = name
        self.type_annotation = type_annotation
        self.location = location
        self.is_priv = is_priv

    def to_dict(self) -> dict[str, Any]:
        """Convert to dictionary representation"""
        return {
            'name': self.name,
            'type_annotation': self.type_annotation,
            'is_priv': self.is_priv,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            }
        }


@dataclass
class StructDefinitionNode(ASTNode):
    """Struct definition AST node: struct Name { field: type, ... }"""
    name: str
    fields: list[StructFieldNode]

    def __init__(self, name: str, fields: list[StructFieldNode], location: SourceLocation):
        self.type = NodeType.STRUCT_DEFINITION
        self.location = location
        self.name = name
        self.fields = fields

    def to_dict(self) -> dict[str, Any]:
        """Convert to dictionary representation"""
        return {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            },
            'name': self.name,
            'fields': [f.to_dict() if hasattr(f, 'to_dict') else str(f) for f in self.fields]
        }


@dataclass
class StructInstantiationNode(ASTNode):
    """Struct instantiation AST node: Name{field: val, ...}"""
    struct_name: str
    field_values: dict[str, ASTNode]

    def __init__(self, struct_name: str, field_values: dict[str, ASTNode], location: SourceLocation):
        self.type = NodeType.STRUCT_INSTANTIATION
        self.location = location
        self.struct_name = struct_name
        self.field_values = field_values


@dataclass
class EnumVariantNode:
    """Enum variant: NAME or NAME(value)"""
    name: str
    value: Optional[Any]  # Optional associated value
    location: SourceLocation
    # internal-ref (F1, NC_ENUM_PACK): payload-types bij variant-vorm
    # `Name(type, type, ...)`; lege lijst = geen payload. Alleen gevuld
    # wanneer de parser de variant-met-haakjes-vorm ziet.
    payload_types: Optional[list] = None

    def __init__(self, name: str, value: Optional[Any], location: SourceLocation,
                 payload_types: Optional[list] = None):
        self.name = name
        self.value = value
        self.location = location
        self.payload_types = payload_types

    def to_dict(self) -> dict[str, Any]:
        return {
            'name': self.name,
            'value': self.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column
            }
        }


@dataclass
class EnumDefinitionNode(ASTNode):
    """Enum definition AST node: enum Name { VARIANT1, VARIANT2 = value, ... }"""
    name: str
    variants: list[EnumVariantNode]

    def __init__(self, name: str, variants: list[EnumVariantNode], location: SourceLocation):
        self.type = NodeType.ENUM_DEFINITION
        self.location = location
        self.name = name
        self.variants = variants

    def to_dict(self) -> dict[str, Any]:
        return {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            },
            'name': self.name,
            'variants': [v.to_dict() for v in self.variants]
        }


@dataclass
class ImplBlockNode(ASTNode):
    """Impl block AST node: impl TypeName { fn method1(...) { ... } fn method2(...) { ... } }
    
    Each function inside the block is a FunctionDefinitionNode with impl_target set
    to the target type name, enabling proper name mangling (TypeName_method).
    """
    target: str                        # The struct/type name being implemented
    methods: list[FunctionDefinitionNode]

    def __init__(self, target: str, methods: list[FunctionDefinitionNode], location: SourceLocation):
        self.type = NodeType.IMPL_BLOCK
        self.location = location
        self.target = target
        self.methods = methods

    def to_dict(self) -> dict[str, Any]:
        return {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            },
            'target': self.target,
            'methods': [m.to_dict() for m in self.methods]
        }


@dataclass
class TraitMethodSignatureNode(ASTNode):
    """Trait method signature: fn name(params) -> return_type
    
    Can optionally have a body for default implementations (Phase 2).
    """
    name: str
    params: list  # parameter list
    return_type: Optional[str] = None
    has_body: bool = False
    body: Optional[list] = None  # For default implementations (Phase 2)

    def __init__(self, name: str, params: list, return_type: Optional[str] = None,
                 has_body: bool = False, body: Optional[list] = None, 
                 location: Optional[SourceLocation] = None):
        self.type = NodeType.FUNCTION_DEFINITION  # closest match
        self.location = location or SourceLocation("<unknown>", 0, 0, 0)
        self.name = name
        self.params = params
        self.return_type = return_type
        self.has_body = has_body
        self.body = body

    def to_dict(self) -> dict[str, Any]:
        result = {
            'type': 'trait_method_signature',
            'name': self.name,
            'params': self.params,
            'return_type': self.return_type,
            'has_body': self.has_body,
        }
        if self.location:
            result['location'] = {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            }
        if self.body is not None:
            result['body'] = [s.to_dict() if isinstance(s, ASTNode) else s for s in self.body]
        return result


@dataclass
class TraitDefinitionNode(ASTNode):
    """Trait definition AST node: trait Name { fn method1(...); fn method2(...) -> RetType; }
    
    Defines a trait with required method signatures.
    """
    name: str
    methods: list  # list of TraitMethodSignatureNode

    def __init__(self, name: str, methods: list, location: SourceLocation):
        self.type = NodeType.TRAIT_DEFINITION
        self.location = location
        self.name = name
        self.methods = methods

    def to_dict(self) -> dict[str, Any]:
        return {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            },
            'name': self.name,
            'methods': [m.to_dict() for m in self.methods]
        }


@dataclass
class TraitImplNode(ASTNode):
    """Trait implementation AST node: impl TraitName for TypeName { fn method1(...) { ... } }
    
    Implements a trait for a specific type. Methods are full FunctionDefinitionNodes.
    """
    trait_name: str
    target_type: str
    methods: list  # list of FunctionDefinitionNode

    def __init__(self, trait_name: str, target_type: str, methods: list, location: SourceLocation):
        self.type = NodeType.TRAIT_IMPL
        self.location = location
        self.trait_name = trait_name
        self.target_type = target_type
        self.methods = methods

    def to_dict(self) -> dict[str, Any]:
        return {
            'type': self.type.value,
            'location': {
                'file': self.location.file,
                'line': self.location.line,
                'column': self.location.column,
                'offset': self.location.offset
            },
            'trait_name': self.trait_name,
            'target_type': self.target_type,
            'methods': [m.to_dict() for m in self.methods]
        }


@dataclass
class FieldAccessNode(ASTNode):
    """Field access AST node: obj.field"""
    object: ASTNode
    field_name: str

    def __init__(self, object: ASTNode, field_name: str, location: SourceLocation):
        self.type = NodeType.FIELD_ACCESS
        self.location = location
        self.object = object
        self.field_name = field_name


@dataclass
class FieldAssignmentNode(ASTNode):
    """Field assignment AST node: obj.field = val"""
    object: ASTNode
    field_name: str
    value: ASTNode

    def __init__(self, object: ASTNode, field_name: str, value: ASTNode, location: SourceLocation):
        self.type = NodeType.FIELD_ASSIGNMENT
        self.location = location
        self.object = object
        self.field_name = field_name
        self.value = value


class TernaryExpressionNode(ASTNode):
    """Ternary expression: condition ? true_expr : false_expr"""
    condition: ASTNode
    true_expr: ASTNode
    false_expr: ASTNode

    def __init__(self, condition: ASTNode, true_expr: ASTNode, false_expr: ASTNode, location: SourceLocation):
        self.type = NodeType.TERNARY_EXPRESSION
        self.location = location
        self.condition = condition
        self.true_expr = true_expr
        self.false_expr = false_expr



class ArrayIndexNode(ASTNode):
    """Array indexing AST node: arr[index]"""
    array: ASTNode
    index: ASTNode

    def __init__(self, array: ASTNode, index: ASTNode, location: SourceLocation):
        self.type = NodeType.ARRAY_INDEX
        self.location = location
        self.array = array
        self.index = index


class NoodleParserNew:
    """
    New Noodle Parser - No infinite loops!

    Key improvements:
    1. Always consumes tokens on error paths
    2. Proper synchronization on semicolons, braces, EOF
    3. Clear error messages with error codes and suggestions
    """

    def __init__(self, source: str, filename: str = "<source>"):
        """Initialize parser with source code"""
        self.source = source
        self.filename = filename
        self.lexer = NoodleLexer(source, filename)
        self.tokens: list[Token] = []
        self.position: int = 0
        self.errors: list = []
        # Enhanced error reporter
        self.error_reporter = ErrorReporter()
        # INDENT/DEDENT nesting tracker to prevent nested blocks
        # from consuming each other's DEDENT tokens
        self._indent_depth: int = 0

    def _advance(self) -> Optional[Token]:
        """Advance to next token, return current token"""
        if self.position < len(self.tokens):
            token = self.tokens[self.position]
            self.position += 1
            return token
        return None

    def _peek(self) -> Optional[Token]:
        """Peek at current token without consuming"""
        if self.position < len(self.tokens):
            return self.tokens[self.position]
        return None

    def _peek_next(self) -> Optional[Token]:
        """Peek at the token after current"""
        if self.position + 1 < len(self.tokens):
            return self.tokens[self.position + 1]
        return None

    def _peek_second_is_rbracket(self) -> bool:
        """NOO-3455: true als de token NA de huidige een RBRACKET is.
        Gebruikt voor vaste-grootte array-suffixes `Type[N]`."""
        nxt = self._peek_next()
        return nxt is not None and nxt.type == TokenType.RBRACKET

    def _previous(self) -> Optional[Token]:
        """Get previous token"""
        if self.position > 0:
            return self.tokens[self.position - 1]
        return None

    def _error(self, message: str):
        """Raise a parse error with location information"""
        loc = ""
        prev = self._previous()
        if prev and hasattr(prev, 'location') and prev.location:
            loc = f" at {prev.location}"
        elif prev:
            loc = f" near '{prev.value}'"
        raise SyntaxError(f"Parse error{loc}: {message}")

    def _check(self, token_type: TokenType) -> bool:
        """Check if current token is of given type.
        When past all tokens (_peek() returns None), treat as EOF.
        This prevents infinite loops in while loops that check not self._check(TokenType.EOF).
        """
        token = self._peek()
        if token is None:
            return token_type == TokenType.EOF
        return token.type == token_type

    def _match(self, *token_types: TokenType) -> bool:
        """Check if current token matches any of given types, consume if true"""
        for token_type in token_types:
            if self._check(token_type):
                self._advance()
                return True
        return False

    def _consume(self, token_type: TokenType, message: str) -> Token:
        """Consume token of given type or raise error with helpful message"""
        if self._check(token_type):
            return self._advance()

        # Error: current token doesn't match
        token = self._peek()
        location = token.location if token else SourceLocation(self.filename, 0, 0, 0)
        
        # Build helpful suggestions based on what was expected
        suggestions = []
        found = token.type.value if token else "EOF"
        
        if token_type == TokenType.IDENTIFIER:
            suggestions.append(ErrorSuggestion(
                message="Expected a name for a variable, function, or type",
                confidence=0.9
            ))
        elif token_type == TokenType.SEMICOLON:
            suggestions.append(ErrorSuggestion(
                message="Add a semicolon (;) to end the statement",
                replacement=";",
                confidence=0.95
            ))
        elif token_type == TokenType.LBRACE:
            suggestions.append(ErrorSuggestion(
                message="Add an opening brace ({) to start a block",
                replacement="{",
                confidence=0.9
            ))
        elif token_type == TokenType.RBRACE:
            suggestions.append(ErrorSuggestion(
                message="Add a closing brace (}) to end the block",
                replacement="}",
                confidence=0.9
            ))
        elif token_type == TokenType.LPAREN:
            suggestions.append(ErrorSuggestion(
                message="Add an opening parenthesis (()",
                replacement="(",
                confidence=0.9
            ))
        elif token_type == TokenType.RPAREN:
            suggestions.append(ErrorSuggestion(
                message="Add a closing parenthesis ())",
                replacement=")",
                confidence=0.9
            ))
        elif token_type in (TokenType.COLON, TokenType.DOUBLE_COLON):
            suggestions.append(ErrorSuggestion(
                message="Add a colon (:) for type annotation",
                replacement=":",
                confidence=0.85
            ))
        
        # IMPORTANT: Still consume token to avoid infinite loop!
        if token:
            self._advance()
        
        error = self._create_parser_error(
            ErrorCode.EXPECTED_TOKEN,
            f"Expected {token_type.value}, found {found}. {message}",
            location,
            suggestions
        )
        
        raise error

    def _consume_identifier_or_keyword(self, message: str) -> Token:
        """Consume an IDENTIFIER or any keyword token as an identifier name.
        Many .nc files use reserved keywords (fn, def, default, from, etc.)
        as parameter names, variable names, field names, etc.
        """
        # All keyword token types that should be accepted as names
        keyword_types = {
            TokenType.FN, TokenType.DEF, TokenType.RETURN, TokenType.LET,
            TokenType.CONST, TokenType.IF, TokenType.ELIF, TokenType.ELSE,
            TokenType.FOR, TokenType.IN, TokenType.WHILE, TokenType.BREAK,
            TokenType.CONTINUE, TokenType.IMPORT, TokenType.FROM, TokenType.AS,
            TokenType.CLASS, TokenType.STRUCT, TokenType.INTERFACE,
            TokenType.IMPLEMENTS, TokenType.EXTENDS, TokenType.TYPE,
            TokenType.ENUM, TokenType.MATCH, TokenType.CASE, TokenType.DEFAULT,
            TokenType.ASYNC, TokenType.AWAIT, TokenType.YIELD,
            TokenType.TRUE, TokenType.FALSE, TokenType.NONE,
            TokenType.EXTERN, TokenType.TENSOR, TokenType.MATMUL,
            TokenType.MODEL, TokenType.INFER, TokenType.TRAIN,
            TokenType.FOREIGN, TokenType.LOOP, TokenType.PUB,
            TokenType.MULTIPLY, TokenType.AMPERSAND, TokenType.PIPE,
            TokenType.TILDE, TokenType.DOLLAR, TokenType.CARET,
            TokenType.LPAREN, TokenType.RPAREN, TokenType.SEMICOLON,
            TokenType.NOT, TokenType.RAISE,  # NOO-3455: fn not() / fn raise() als naam
        }
        token = self._peek()
        if token is not None and (token.type == TokenType.IDENTIFIER or token.type in keyword_types):
            return self._advance()
        # Fall back to regular _consume which will produce a nice error
        return self._consume(TokenType.IDENTIFIER, message)

    def _looks_like_match_statement(self) -> bool:
        """NOO-3455: True alleen als na het match-expressie-deel een openings-{
        volgt vóórdat een assignment/dot/semicolon/newline/operator verschijnt.
        Anders is 'match' een gewone variabelenaam (bv. `match = false`)."""
        depth = 0
        for i in range(self.position + 1, min(self.position + 40, len(self.tokens))):
            t = self.tokens[i].type
            if t in (TokenType.LPAREN, TokenType.LBRACKET):
                depth += 1
            elif t in (TokenType.RPAREN, TokenType.RBRACKET):
                if depth == 0:
                    return False
                depth -= 1
            elif depth == 0:
                if t == TokenType.LBRACE:
                    return True
                if t in (TokenType.ASSIGN, TokenType.DOT, TokenType.SEMICOLON,
                         TokenType.NEWLINE, TokenType.COMMA, TokenType.RPAREN,
                         TokenType.RBRACE, TokenType.ARROW, TokenType.PLUS,
                         TokenType.MINUS, TokenType.MULTIPLY, TokenType.DIVIDE):
                    return False
        return False

    def _consume_generic_params(self) -> tuple:
        """Consume <T> or <T, U> or <T: TraitName> generic parameters after a name.
        Returns (generic_string, trait_bounds_dict) where:
          generic_string is like '<T>' or '<K, V>' or '' if no generics.
          trait_bounds_dict maps param_name -> list of trait names, e.g. {'T': ['Comparable']}
        """
        if not self._check(TokenType.LT):
            return ("", {})
        result = "<"
        self._advance()  # consume <
        trait_bounds = {}
        while not self._check(TokenType.GT) and not self._check(TokenType.EOF):
            tok = self._advance()
            if tok:
                result += tok.value
                param_name = tok.value
                # Check for trait bound: T: TraitName
                if self._match(TokenType.COLON):
                    # Parse trait name(s)
                    bound_tok = self._advance()
                    if bound_tok:
                        bound_name = bound_tok.value
                        result += ":" + bound_name
                        trait_bounds[param_name] = [bound_name]
                        # Support multiple bounds: T: Trait1 + Trait2
                        while self._check(TokenType.PLUS) or (bound_tok and hasattr(self, '_match') and self._check(TokenType.PLUS)):
                            pass  # TODO: multi-bound support
            if not self._match(TokenType.COMMA):
                break
        if self._check(TokenType.GT):
            self._advance()  # consume >
            result += ">"
        return (result, trait_bounds)

    def _parse_dict_literal(self) -> ASTNode:
        """Parse dict/map literal: {key: value, key2: value2} or {}"""
        location = self._peek().location if self._peek() else SourceLocation(self.filename, 0, 0, 0)
        self._advance()  # consume {
        
        entries = []
        
        # Empty dict: {}
        if self._check(TokenType.RBRACE):
            self._advance()  # consume }
            return DictLiteralNode(entries, location)
        
        # Parse entries: key: value, ...
        while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
            # Parse key
            if self._check(TokenType.IDENTIFIER) or self._check(TokenType.STRING) or self._check(TokenType.NUMBER):
                key_token = self._advance()
                key = key_token.value
            elif self._check(TokenType.TRUE) or self._check(TokenType.FALSE) or self._check(TokenType.NONE):
                key_token = self._advance()
                key = key_token.value
            else:
                key_expr = self._parse_expression()
                key = str(key_expr) if key_expr else ""
            
            # Colon separator (dict entry) vs comma (set-like)
            if self._check(TokenType.COLON):
                self._advance()  # consume :
                value = self._parse_expression()
                entries.append((key, value))
            else:
                # Set-like: just values
                entries.append((key, None))
            
            if not self._match(TokenType.COMMA):
                break
        
        # Consume closing }
        if self._check(TokenType.RBRACE):
            self._advance()
        
        return DictLiteralNode(entries, location)

    def _fn_paren_is_lambda(self) -> bool:
        """Disambiguatie: `fn(` in expressie-positie = lambda alléén als na de
        matchende `)` een `{` (body) of `->` (return type) volgt. Anders is
        `fn` een functie-variabele die aangeroepen wordt."""
        depth = 0
        i = self.position + 1  # staat op de LPAREN na `fn`
        while i < len(self.tokens):
            t = self.tokens[i].type
            if t == TokenType.LPAREN:
                depth += 1
            elif t == TokenType.RPAREN:
                depth -= 1
                if depth == 0:
                    nxt = self.tokens[i + 1].type if i + 1 < len(self.tokens) else None
                    return nxt in (TokenType.LBRACE, TokenType.ARROW)
            i += 1
        return False

    def _parse_inline_lambda(self) -> ASTNode:
        """Parse inline lambda: fn(params) -> RetType { body } or fn(params) { body }"""
        location = self._peek().location if self._peek() else SourceLocation(self.filename, 0, 0, 0)
        self._advance()  # consume 'fn'
        
        # Parameters
        self._consume(TokenType.LPAREN, "Expected '(' after inline fn")
        params = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            # NOO-3455: Python-vorm `fn(*args) { ... }` (operator.nc): de `*`
            # staat VOOR de parameternaam; geen pack in NC -> list-argument
            # (zelfde afbeelding als `*args` bij fn-definities).
            _stars = 0
            while self._check(TokenType.MULTIPLY) and _stars < 2:
                self._advance()
                _stars += 1
            pname = self._consume_identifier_or_keyword("Expected parameter name in lambda")
            ptype = None
            if self._match(TokenType.COLON):
                ptype = self._parse_type_annotation()
            # NOO-3455: vararg-param zonder type -> list-argument.
            if ptype is None:
                if _stars:
                    ptype = "list" if _stars == 1 else "dict"
                elif self._match(TokenType.MULTIPLY):
                    ptype = "list"
            params.append(ParameterNode(pname.value, ptype, pname.location))
            if not self._match(TokenType.COMMA):
                break
        self._consume(TokenType.RPAREN, "Expected ')' after lambda parameters")
        
        # Optional return type
        ret_type = None
        if self._match(TokenType.ARROW):
            ret_type = self._parse_type_annotation()
        
        # Body: either { } block or single expression
        body = []
        if self._check(TokenType.LBRACE):
            self._advance()  # consume {
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                if self._match(TokenType.SEMICOLON) or self._match(TokenType.NEWLINE):
                    continue
                old = self.position
                try:
                    stmt = self._parse_statement()
                    if stmt:
                        body.append(stmt)
                except Exception:
                    self._synchronize()
                if self.position == old and not self._check(TokenType.RBRACE):
                    self._advance()
            if self._check(TokenType.RBRACE):
                self._advance()  # consume }
        else:
            # Single expression body
            expr = self._parse_expression()
            if expr:
                body.append(ExpressionStatementNode(expr, expr.location if hasattr(expr, 'location') else location))
        
        return FunctionDefinitionNode("lambda", params, ret_type, body, location)

    def _synchronize(self) -> None:
        """
        Synchronize parser after error
        Consume tokens until we hit a statement boundary
        """
        while self._peek() is not None:
            # Synchronize on semicolon or right brace
            if self._previous() and self._previous().type in (TokenType.SEMICOLON, TokenType.RBRACE):
                return

            # Stop at keywords that start statements
            if self._check(TokenType.DEF) or self._check(TokenType.FN) or self._check(TokenType.LET) or self._check(TokenType.CONST) or \
               self._check(TokenType.IF) or self._check(TokenType.WHILE) or \
               self._check(TokenType.FOR) or self._check(TokenType.RETURN) or \
               self._check(TokenType.TYPE) or self._check(TokenType.STRUCT):
                return

            # Stop at DEDENT tokens (block boundary) - prevents swallowing nested functions
            if self._check(TokenType.DEDENT):
                return

            # Otherwise consume and try again
            self._advance()
    
    def _create_parser_error(
        self,
        error_code: ErrorCode,
        message: str,
        location: SourceLocation,
        suggestions: list = None
    ) -> ParserError:
        """Create a parser error with source context and suggestions"""
        error = ParserError(
            error_code=error_code,
            message=message,
            location=location,
            severity="error",
            source_lines=build_source_context(self.source, location),
            suggestions=suggestions or []
        )
        self.error_reporter.add_error(error)
        return error


    @staticmethod
    def _uses_indent_syntax(source):
        import re as _re
        source_stripped = source.rstrip()
        
        # Count lines ending with ':' vs '{' to determine primary block syntax.
        # Files like parser.nc and vm.nc use colon-indent for structs/fn signatures
        # even if inline braces appear inside function bodies.
        #
        # Also recognize fn signatures with return type annotations like:
        #   fn main(): int        (ends with type, not ':')
        #   fn add(a: int, b: int): i64
        lines = source_stripped.split(chr(10))
        colon_end = 0
        brace_end = 0
        # Pattern: fn ... ():  Type  (return type annotation after closing paren)
        # Exclude 'extern fn' declarations -- they don't introduce blocks
        # NOO-3455: ook array/pointer return-types na ':' tellen mee
        # (bv. `fn random_bytes(n: int): [int]`, `fn f(): *List`) — anders wordt
        # een colon-indent-bestand als brace-mode gelezen en faalt elke
        # indent-body. Brace-stijl blijft uitgesloten ('{' niet op de regel).
        fn_return_type_pat = _re.compile(r'^\s*(?!extern\b)fn\s+\w+[^)]*\)\s*:\s*[\w\*\^\+\[]')

        for line in lines:
            s = line.rstrip()
            if not s or s.startswith('//'):
                continue
            # Only count lines that introduce blocks (fn, struct, if, etc.)
            if s.endswith(':') and _re.match(r'^\s*(fn|if|while|for|else|struct|impl|let|const)\b', s):
                colon_end += 1
            # Also match fn signatures with return type: fn name(...): Type
            # Exclude inline brace-style: fn foo(): int { ... }
            elif fn_return_type_pat.match(s) and '{' not in s:
                colon_end += 1
            elif s.endswith('{'):
                brace_end += 1
        
        total = colon_end + brace_end
        if total == 0:
            return False
        
        # If more than 30% of block-intro lines use colon syntax, use indent tokenizer
        if colon_end / total > 0.3:
            return True
        
        return False

    def _parse_block_body(self):
        if self._check(TokenType.INDENT):
            self._indent_depth += 1
            self._advance()  # Consume INDENT
            body = []
            while not self._check(TokenType.DEDENT) and not self._check(TokenType.EOF):
                if self._match(TokenType.NEWLINE):
                    continue
                old = self.position
                try:
                    stmt = self._parse_statement()
                    if stmt: body.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
                    self._synchronize()
                if self.position == old: self._advance()
            self._match(TokenType.DEDENT)
            self._indent_depth -= 1
            return body
        self._consume(TokenType.LBRACE, "Expected '{'")
        body = []
        while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
            if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT) \
                    or self._match(TokenType.SEMICOLON):  # NOO-3455: stray ';' na '}' (reprlib)
                continue
            old = self.position
            try:
                stmt = self._parse_statement()
                if stmt: body.append(stmt)
            except ParserError as e:
                self.errors.append(e)
                self._synchronize()
            if self.position == old and not self._check(TokenType.RBRACE): self._advance()
        self._consume(TokenType.RBRACE, "Expected '}'")
        return body

    def parse(self) -> ProgramNode:
        """Parse source code into AST"""
        # Tokenize - use regular tokenize for { } syntax
        # tokenize_with_indentation is for Python-like indent-based syntax
        if self._uses_indent_syntax(self.source):
            lexer_result = self.lexer.tokenize_with_indentation()
        else:
            lexer_result = self.lexer.tokenize()
        self.tokens = lexer_result
        self.errors = self.lexer.errors.copy()

        # Copy lexer errors to reporter but CONTINUE parsing
        for error in self.errors:
            self.error_reporter.add_error(error)

        self.position = 0
        statements = []
        
        # DEBUG: Track iterations to detect infinite loop
        iteration_count = 0
        max_iterations = len(self.tokens) * 2 + 100  # Safety limit

        # Main parse loop - CRITICAL: Always advance position!
        while not self._check(TokenType.EOF) and self.position < len(self.tokens):
            iteration_count += 1
            if iteration_count > max_iterations:
                # Emergency break - something is wrong
                current = self._peek()
                raise RuntimeError(f"Parser infinite loop detected at position {self.position}, token: {current}")
            
            if self._match(TokenType.DEDENT) or self._match(TokenType.NEWLINE):
                continue
            old_position = self.position
            try:
                stmt = self._parse_statement()
                if stmt is not None:
                    statements.append(stmt)
            except ParserError as e:
                self.errors.append(e)
                self._synchronize()

            # CRITICAL: Prevent infinite loop - always advance if stuck
            if self.position == old_position and not self._check(TokenType.EOF):
                # Force advance if we didn't move
                self._advance()
            if self.position >= len(self.tokens):
                break

        location = SourceLocation(self.filename, 0, 0, 0)
        # NOO-3455: `export a, b;`-lijsten toepassen: genoemde top-level
        # definities worden pub; de ExportListNode zelf verlaat het programma.
        export_names = set()
        for st in statements:
            if type(st).__name__ == 'ExportListNode':
                export_names.update(getattr(st, 'names', None) or [])
        if export_names:
            kept = []
            for st in statements:
                if type(st).__name__ == 'ExportListNode':
                    continue
                if getattr(st, 'name', None) in export_names:
                    try:
                        st.is_pub = True
                    except Exception:
                        pass
                kept.append(st)
            statements = kept
        return ProgramNode(statements, location)

    def _parse_statement(self) -> Optional[ASTNode]:
        """Parse a statement"""
        # static mut declaration: static mut name: Type = value
        if self._peek() and self._peek().type == TokenType.IDENTIFIER and self._peek().value == 'static':
            self._advance()  # consume 'static'
            is_mut = False
            if self._check(TokenType.MUT):
                is_mut = True
                self._advance()  # consume 'mut'
            # Parse as let statement
            return self._parse_let_statement()

        # internal-ref: async modifier op fn/def (zelfde patroon als pub-modifier)
        if self._check(TokenType.ASYNC):
            self._advance()  # consume 'async'
            if not (self._check(TokenType.DEF) or self._check(TokenType.FN)):
                self._error("Expected 'fn' or 'def' after 'async'")
            self._advance()  # consume DEF/FN vóór _parse_function_definition (verwacht naam)
            return self._parse_function_definition_with_async()

        # NOO-3455: JS/Python-port-vorm `func name(params) { ... }` (re.nc) =
        # fn-definitie. Alleen als na `func` een identifier komt; `func(...)` in
        # expressie-positie blijft een lambda (zie _parse_primary).
        if self._check(TokenType.IDENTIFIER) and self._peek() is not None \
                and self._peek().value == 'func' and self._peek_next() is not None \
                and self._peek_next().type == TokenType.IDENTIFIER:
            self._advance()  # consume 'func'
            return self._parse_function_definition()

        # NOO-3455: `export a, b, c;` (Python/JS-port, re.nc): lijst van namen
        # die pub worden. De lijst wordt in parse() toegepast op de top-level
        # definities en zelf uit het programma verwijderd.
        if self._check(TokenType.IDENTIFIER) and self._peek() is not None \
                and self._peek().value == 'export' and self._peek_next() is not None \
                and self._peek_next().type == TokenType.IDENTIFIER:
            exp_tok = self._advance()  # 'export'
            names = []
            while self._check(TokenType.IDENTIFIER):
                tok = self._advance()
                if tok is not None:
                    names.append(tok.value)
                if not self._match(TokenType.COMMA):
                    break
            self._match(TokenType.SEMICOLON)
            return ExportListNode(names, exp_tok.location if exp_tok else None)

        # NOO-3455: `delete seq[key];` (Python/JS-port, operator.nc delitem):
        # element-verwijdering -> runtime-call __nc_delete_at(seq, key) als
        # expression-statement. Alleen op de `naam[...]`-vorm; anders error.
        if self._check(TokenType.IDENTIFIER) and self._peek() is not None \
                and self._peek().value == 'delete' and self._peek_next() is not None \
                and self._peek_next().type in (TokenType.IDENTIFIER, TokenType.LPAREN):
            del_tok = self._advance()  # 'delete'
            target = self._parse_expression()
            if not isinstance(target, ArrayIndexNode):
                self._error("Expected 'name[index]' after 'delete'")
            self._match(TokenType.SEMICOLON)
            loc = del_tok.location if del_tok is not None else None
            return ExpressionStatementNode(
                FunctionCallNode(IdentifierNode("__nc_delete_at", loc),
                                 [target.array, target.index], loc), loc)

        # Let statement
        if self._match(TokenType.LET) or self._match(TokenType.CONST):
            return self._parse_let_statement()

        # Walrus operator: name := value (shorthand for let name = value)
        if self._check(TokenType.IDENTIFIER):
            next_pos = self.position + 1
            if next_pos < len(self.tokens) and self.tokens[next_pos].type == TokenType.WALRUS:
                name_token = self._advance()  # consume identifier
                self._advance()  # consume :=
                initializer = self._parse_expression()
                self._match(TokenType.SEMICOLON)
                return LetStatementNode(name_token.value, None, initializer, name_token.location, mutable=False)

        # internal-ref: pub-modified top-level definitions (pub fn/type/enum/struct/extern)
        # internal-ref: pub(crate) — crate-scope variant, ALLEEN op fn (fn-only
        # besluit: types hangen aan de struct-veld-privacy van internal-ref).
        # Lexing: 'pub' '(crate)' = PUB IDENT(value='crate') LPAREN RPAREN —
        # de '(crate)' tokens worden hier expliciet geconsumeerd.
        if self._check(TokenType.PUB):
            self._advance()  # consume 'pub'
            _is_crate_scope = False
            if self._check(TokenType.LPAREN):
                # 'pub(crate)': LPAREN IDENT('crate') RPAREN
                self._advance()  # consume '('
                if self._check(TokenType.IDENTIFIER) \
                        and str(getattr(self._peek(), 'value', '')) == 'crate':
                    self._advance()  # consume 'crate'
                    if self._check(TokenType.RPAREN):
                        self._advance()  # consume ')'
                        _is_crate_scope = True
                    else:
                        self._error("Expected ')' after 'pub(crate'")
                else:
                    self._error("Expected 'crate' after 'pub('")
            if self._check(TokenType.DEF) or self._check(TokenType.FN):
                self._advance()  # consume DEF/FN vóór _parse_function_definition (verwacht naam)
                node = self._parse_function_definition()
                if node is not None and _is_crate_scope:
                    node.is_crate = True
            elif self._check(TokenType.IDENTIFIER) \
                    and str(getattr(self._peek(), 'value', '')) == 'use':
                # internal-ref: `pub(crate) use naam` (na cli-herschrijving; ook
                # direct geschreven) — her-export van een crate-fn naar
                # gebruikerscode (init.nc-patroon). Werkt ZONDER (crate)-scope
                # (conventie: 'pub use', zoals Rust). Geparst als PubUseNode;
                # semantiek: cli injecteert hem als crate-markers in de
                # samengeplakte source, de converter registreert de re-export.
                self._advance()  # consume 'use' (identifier-token)
                if not self._check(TokenType.IDENTIFIER):
                    self._error("Expected identifier after 'pub use'")
                _name_tok = self._advance()
                if self._check(TokenType.SEMICOLON):
                    self._advance()
                node = PubUseNode(name=_name_tok.value, location=_name_tok.location)
            elif self._check(TokenType.TYPE):
                if _is_crate_scope:
                    self._error("pub(crate) is fn-only (internal-ref): types gebruiken priv-velden (internal-ref) voor veld-privacy")
                self._advance()
                node = self._parse_type_alias()
            elif self._check(TokenType.ENUM):
                if _is_crate_scope:
                    self._error("pub(crate) is fn-only (internal-ref)")
                self._advance()
                node = self._parse_enum_definition()
            elif self._check(TokenType.STRUCT):
                if _is_crate_scope:
                    self._error("pub(crate) is fn-only (internal-ref)")
                self._advance()
                node = self._parse_struct_definition()
            elif self._check(TokenType.CONST):
                # NOO-3455: `pub const NAME: T = v;` op top-level (bv. signal.nc)
                self._advance()  # consume 'const'
                node = self._parse_let_statement()
            elif self._check(TokenType.EXTERN):
                if _is_crate_scope:
                    self._error("pub(crate) is fn-only (internal-ref)")
                self._advance()
                if self._check(TokenType.DEF) or self._check(TokenType.FN):
                    node = self._parse_extern_fn()
                elif self._check(TokenType.STRUCT):
                    node = self._parse_extern_struct()
                else:
                    self._error("Expected 'fn', 'def' or 'struct' after 'pub extern'")
            else:
                self._error("Expected 'fn', 'type', 'enum', 'struct' or 'extern' after 'pub'")
            if node is not None:
                node.is_pub = True
            return node

        # Function definition (both 'def' and 'fn' keywords)
        # fn IDENTIFIER(...): function definition
        # fn(...): inline lambda
        # fn: identifier (variable/parameter named 'fn')
        if self._check(TokenType.DEF) or self._check(TokenType.FN):
            next_pos = self.position + 1
            # NOO-3455: `fn` als LAATSTE token (of direct gevolgd door regel-einde)
            # is een onvolledige definitie, geen identifier
            # (test_parser_silent_failures::test_incomplete_function_definition).
            if next_pos >= len(self.tokens) or self.tokens[next_pos].type in (
                    TokenType.EOF, TokenType.NEWLINE, TokenType.DEDENT):
                self.errors.append(ParserError("Expected function name after 'fn'",
                                               location=self._peek().location if self._peek() else None))
                return None
            # Accept IDENTIFIER or keyword-as-name (e.g., 'matmul' is TokenType.MATMUL)
            # as long as it's followed by '(' — that's definitely a function definition
            if next_pos < len(self.tokens):
                next_tok = self.tokens[next_pos]
                next_next = self.tokens[next_pos + 1] if next_pos + 1 < len(self.tokens) else None
                if next_tok.type == TokenType.IDENTIFIER and next_next and next_next.type == TokenType.LPAREN:
                    # fn NAME(...): definitely a function definition
                    self._advance()  # consume DEF/FN
                    return self._parse_function_definition()
                elif next_next and next_next.type == TokenType.LPAREN:
                    # fn KEYWORD_NAME(...): e.g., fn matmul(...) where 'matmul' is tokenized as MATMUL
                    self._advance()  # consume DEF/FN
                    return self._parse_function_definition()
            # fn followed by ( or : or , etc - treat as identifier/expression
            # Fall through to expression parsing below

        # If statement
        if self._match(TokenType.IF):
            return self._parse_if_statement()

        # While statement
        if self._match(TokenType.WHILE):
            return self._parse_while_statement()

        # Loop statement (infinite loop: loop { body })
        if self._match(TokenType.LOOP):
            return self._parse_loop_statement()

        # For statement
        if self._match(TokenType.FOR):
            return self._parse_for_statement()

        # Return statement
        if self._match(TokenType.RETURN):
            return self._parse_return_statement()

        # Break statement
        if self._match(TokenType.BREAK):
            location = self._previous().location
            # Optional semicolon
            self._match(TokenType.SEMICOLON)
            return BreakStatementNode(location)

        # Continue statement
        if self._match(TokenType.CONTINUE):
            location = self._previous().location
            # Optional semicolon
            self._match(TokenType.SEMICOLON)
            return ContinueStatementNode(location)

        # Raise statement: raise "message" [, code]
        if self._match(TokenType.RAISE):
            location = self._previous().location
            msg_expr = self._parse_expression()
            code_expr = None
            if self._match(TokenType.COMMA):
                code_expr = self._parse_expression()
            self._match(TokenType.SEMICOLON)
            return RaiseStatementNode(msg_expr, code_expr, location)

        # Try/catch statement: try { ... } catch { ... }
        if self._match(TokenType.TRY):
            location = self._previous().location
            try_body = self._parse_block_body()
            catch_body = []
            # Optional 'catch' keyword
            self._match(TokenType.CATCH)
            # NOO-3455: exception-variabele na `catch`: `catch e {`, `catch (e) {`
            # of `catch Err(e) {` (workerpool, parallel). Gebonden aan de
            # exception-naam van de runtime (__nc_last_error_name) in nc_to_nir.
            error_var = None
            if self._check(TokenType.IDENTIFIER) and self._peek_next() is not None:
                if self._peek_next().type == TokenType.LBRACE:
                    error_var = self._advance().value
                elif self._peek_next().type == TokenType.LPAREN:
                    self._advance()  # exception-type naam (bv. Err)
            if self._match(TokenType.LPAREN):
                if self._check(TokenType.IDENTIFIER):
                    error_var = self._advance().value
                if self._match(TokenType.COLON):   # catch (e: Error)
                    self._parse_type_annotation()
                self._consume(TokenType.RPAREN, "Expected ')' after catch variable")
            if self._check(TokenType.LBRACE) or self._check(TokenType.INDENT):
                catch_body = self._parse_block_body()
            self._match(TokenType.SEMICOLON)
            node = TryStatementNode(try_body, catch_body, location)
            node.error_var = error_var
            return node

        # Match statement: match expr { case val { ... } case _ { ... } }
        # NOO-3455: alleen dispatchen als 't echt een match-statement is;
        # 'match' komt ook als gewone variabelenaam voor (log.nc, llvm_generator.nc:
        # `match = false`). Lookahead: assignment/dot/semicolon/newline vóór de
        # openings-{ => gewone expressie.
        if self._check(TokenType.MATCH) and self._looks_like_match_statement():
            self._advance()
            location = self._previous().location
            # Parse the match expression
            match_expr = self._parse_expression()
            # Expect opening brace
            if not self._match(TokenType.LBRACE):
                raise ParserError(f"Expected '{{' after match expression, got {self._peek().type}")
            # Parse cases
            cases = []
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                # Expect 'case'
                if not self._match(TokenType.CASE):
                    raise ParserError(f"Expected 'case' in match body, got {self._peek().type}")
                # Check for default: case _ or case DEFAULT
                is_default = False
                case_value = None
                if self._match(TokenType.DEFAULT) or self._check(TokenType.IDENTIFIER) and self._peek().value == '_':
                    if self._peek().value == '_':
                        self._advance()
                    is_default = True
                else:
                    # Parse the case value (int, string, identifier)
                    case_value = self._parse_primary()
                # Expect block body
                case_body = self._parse_block_body()
                cases.append(MatchCase(value=case_value, is_default=is_default, body=case_body))
            # Consume closing brace
            self._match(TokenType.RBRACE)
            return MatchStatementNode(expr=match_expr, cases=cases, location=location)

        # Import statement
        if self._match(TokenType.IMPORT):
            return self._parse_import_statement()

        # Foreign import statement for multi-language support
        if self._match(TokenType.FOREIGN):
            return self._parse_foreign_import_statement()

        # Class definition
        if self._match(TokenType.CLASS):
            return self._parse_class_definition()

        # Struct definition
        if self._match(TokenType.STRUCT):
            return self._parse_struct_definition()

        # Enum definition
        if self._match(TokenType.ENUM):
            return self._parse_enum_definition()

        # Type alias: type Name = struct { ... } or type Name = enum { ... }
        if self._match(TokenType.TYPE):
            return self._parse_type_alias()

        # Trait definition: trait Name { fn method(...); }
        if self._match(TokenType.TRAIT):
            return self._parse_trait_definition()

        # Impl block: impl TypeName { fn method(...) { ... } }
        # Also: impl TraitName for TypeName { fn method(...) { ... } }
        # Support both TokenType.IMPL (keyword) and IDENTIFIER with value 'impl' (backward compat)
        if self._match(TokenType.IMPL):
            return self._parse_impl_block()
        if self._check(TokenType.IDENTIFIER) and self._peek().value == 'impl':
            self._advance()  # consume 'impl' identifier
            return self._parse_impl_block()

        # Extern declaration (FFI)
        if self._match(TokenType.EXTERN):
            # extern fn name(params) -> type  (already handled)
            # extern struct Name { fields }   (NEW)
            # extern "string" in fn body      (NEW - extern call delegate)
            if self._check(TokenType.DEF) or self._check(TokenType.FN):
                return self._parse_extern_fn()
            elif self._check(TokenType.STRUCT):
                return self._parse_extern_struct()
            elif self._check(TokenType.STRING):
                return self._parse_extern_call_delegate()
            else:
                self._error("Expected 'fn', 'def', 'struct', or string after 'extern'")

        # Expression statement
        expr = self._parse_expression()
        if expr is not None:
            # Optional semicolon
            self._match(TokenType.SEMICOLON)
            return ExpressionStatementNode(expr, expr.location)

        # Raise error instead of silent skip
        current = self._peek()
        if current is not None:
            error = self._create_parser_error(
                ErrorCode.UNEXPECTED_TOKEN,
                f"Unexpected token '{current.value}' - statement could not be parsed",
                current.location,
            )
            raise error
        return None

    def _parse_let_statement(self) -> Optional[ASTNode]:
        """Parse let statement: let [mut] name: type = value"""
        # Check for 'mut' keyword (mutable variable)
        mutable = False
        if self._check(TokenType.MUT):
            mutable = True
            self._advance()  # consume 'mut'
        
        # Get name
        name_token = self._consume_identifier_or_keyword("Expected variable name")
        name = name_token.value

        # Optional type annotation
        type_annotation = None
        if self._match(TokenType.COLON):
            # Use the unified type annotation parser (handles *, <, etc.)
            type_annotation = self._parse_type_annotation()
            if type_annotation is None:
                # Fallback to identifier for backward compatibility
                if self._check(TokenType.IDENTIFIER):
                    type_token = self._advance()
                    type_annotation = type_token.value

                    # Support for generic types: List<float>, Map<string, int>, etc.
                    if self._match(TokenType.LT):
                        # Parse generic type arguments
                        generic_args = []
                        while not self._check(TokenType.GT) and not self._check(TokenType.EOF):
                            if self._match(TokenType.IDENTIFIER):
                                generic_args.append(self._previous().value)
                            elif self._match(TokenType.COMMA):
                                continue
                            else:
                                break

                        self._consume(TokenType.GT, "Expected '>' after generic type arguments")
                        # For now, just append generic args to type annotation as string
                        if generic_args:
                            type_annotation += f"<{', '.join(generic_args)}>"

        # Optional initializer
        initializer = None
        if self._match(TokenType.ASSIGN):
            assign_location = self._previous().location
            initializer = self._parse_expression()
            if initializer is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected value after '=' in variable declaration",
                    assign_location,
                    [
                        ErrorSuggestion(
                            message="Add a value after '=' (e.g., let x = 42)",
                            confidence=0.95
                        )
                    ]
                )
                raise error

        # Optional semicolon
        self._match(TokenType.SEMICOLON)

        location = name_token.location
        return LetStatementNode(name, type_annotation, initializer, location, mutable)

    def _parse_function_definition_with_async(self) -> Optional[ASTNode]:
        """internal-ref: parse fn-definitie na 'async' modifier en markeer is_async."""
        node = self._parse_function_definition()
        if node is not None:
            node.is_async = True
        return node

    def _parse_function_definition(self) -> Optional[ASTNode]:
        """Parse function definition: fn name(params): type { body } OR fn name(params): body (indentation)"""
        # Get name
        name_token = self._consume_identifier_or_keyword("Expected function name")
        name = name_token.value

        # Generic parameters: fn foo<T>(...)
        generic_params, trait_bounds = self._consume_generic_params()
        if generic_params:
            name = name + generic_params

        # Parameters
        self._consume(TokenType.LPAREN, "Expected '(' after function name")
        parameters = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            # Handle 'mut' keyword before parameter name (e.g., mut self, mut x)
            is_mutable = False
            if self._check(TokenType.MUT):
                is_mutable = True
                self._advance()  # consume 'mut'
            # NOO-3455: Python-vorm `*args` / `**kwargs` (itertools, operator):
            # geen pack in NC -> parameter wordt een gewoon list-argument;
            # positionele vararg-calls falen daarna eerlijk op arity.
            _var_stars = 0
            while self._check(TokenType.MULTIPLY) and _var_stars < 2:
                self._advance()
                _var_stars += 1
            param_name = self._consume_identifier_or_keyword("Expected parameter name")
            param_type = None
            if self._match(TokenType.COLON):
                # Use unified type annotation parser (handles *, ^, generics)
                param_type = self._parse_type_annotation()
                if param_type is None:
                    # Fallback to identifier for backward compatibility
                    if self._check(TokenType.IDENTIFIER):
                        type_token = self._previous()
                        param_type = type_token.value
            if _var_stars and param_type is None:
                param_type = "list" if _var_stars == 1 else "dict"
            elif param_type is None and self._check(TokenType.DOTDOTDOT):
                # Go/Rust-vorm `args: ...i64` (sys.nc)
                self._advance()
                inner_t = self._parse_type_annotation()
                param_type = "[" + (inner_t or "int64") + "]"

            # Default value: param: type = expr
            default_val = None
            if self._match(TokenType.ASSIGN):
                default_val = self._parse_expression()
            parameters.append(ParameterNode(param_name.value, param_type, param_name.location, default_val))

            # Comma between parameters
            if not self._match(TokenType.COMMA):
                break

        self._consume(TokenType.RPAREN, "Expected ')' after parameters")

        # Optional return type - distinguish from body colon
        return_type = None
        has_return_type = False
        if self._check(TokenType.COLON):
            nt = self._peek_next()
            if nt and nt.type in (TokenType.IDENTIFIER, TokenType.LBRACKET, TokenType.MULTIPLY, TokenType.POWER, TokenType.CARET, TokenType.TYPE, TokenType.STRING):
                has_return_type = True
                self._advance()
        if has_return_type or self._match(TokenType.ARROW):
            # Use unified type annotation parser (handles *, ^, [], <T>, ?)
            return_type = self._parse_type_annotation()
            if return_type is None:
                # Fallback for edge cases
                if self._check(TokenType.IDENTIFIER):
                    return_type = self._advance().value
                else:
                    return_type = "unknown"
            # Handle optional type: Type?
            if self._check(TokenType.OPTIONAL):
                self._advance()
                if return_type:
                    return_type += "?"

        # Check for arrow function body: fn add(a, b) => a + b
        if self._match(TokenType.FAT_ARROW):
            # Arrow function - parse single expression as body
            expr = self._parse_expression()
            body = [ExpressionStatementNode(expr, expr.location)]
            # Optional semicolon
            self._match(TokenType.SEMICOLON)
        elif self._check(TokenType.INDENT):
            # V3 syntax: indentation-based block
            self._indent_depth += 1
            self._advance()  # Consume INDENT
            body = []
            
            while not self._check(TokenType.DEDENT) and not self._check(TokenType.EOF):
                # Skip NEWLINE tokens
                if self._match(TokenType.NEWLINE):
                    continue
                
                stmt = self._parse_statement()
                if stmt:
                    body.append(stmt)
            
            self._match(TokenType.DEDENT)  # Consume DEDENT (optional)
            self._indent_depth -= 1
        else:
            # Block function with { } - legacy syntax
            self._consume(TokenType.LBRACE, "Expected '{' or INDENT before function body")
            body = []

            # CRITICAL: Loop must advance position - check for EOF to prevent infinite loop
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF) and self.position < len(self.tokens):
                old_pos = self.position
                
                # FIX: Skip NEWLINE and INDENT tokens (generated after { in some cases)
                if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                    continue

                try:
                    stmt = self._parse_statement()
                    if stmt is not None:
                        body.append(stmt)
                        # FIX: Skip NEWLINE/INDENT after each statement
                        while self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                            pass
                except ParserError as e:
                    self.errors.append(e)
                    self._synchronize()

                # CRITICAL: Force advance if we didn't move
                if self.position == old_pos and not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                    self._advance()
                    
                # CRITICAL: Prevent infinite loop in function body
                if self._check(TokenType.EOF):
                    # Hit EOF without finding RBRACE - this is an error
                    location = name_token.location
                    error = self._create_parser_error(
                        ErrorCode.MISSING_CLOSING_BRACE,
                        f"Unterminated function body - missing '}}' for function '{name}'",
                        location,
                        [
                            ErrorSuggestion(
                                message="Add a closing brace (}) to end the function body",
                                confidence=0.95
                            )
                        ]
                    )
                    raise error

            self._consume(TokenType.RBRACE, "Expected '}' after function body")

        location = name_token.location
        return FunctionDefinitionNode(name, parameters, return_type, body, location, generic_params=generic_params if generic_params else None, trait_bounds=trait_bounds if trait_bounds else None)

    def _parse_if_statement(self) -> Optional[ASTNode]:
        """Parse if statement: if condition { then } else { else }"""
        # Get the location of the 'if' keyword for error reporting
        if_token = self._previous()
        if_location = if_token.location if if_token else SourceLocation(self.filename, 0, 0, 0)
        
        # Condition
        condition = self._parse_expression()
        
        # SILENT FAILURE FIX: Check if condition is missing
        if condition is None:
            error = self._create_parser_error(
                ErrorCode.EXPECTED_EXPRESSION,
                "Expected condition after 'if'",
                if_location,
                [
                    ErrorSuggestion(
                        message="Add a condition expression after 'if' (e.g., if x > 0)",
                        confidence=0.95
                    )
                ]
            )
            raise error

        # Then branch - support { }, : INDENT, INDENT (no colon), or inline
        if self._check(TokenType.INDENT):
            # BUG-026 FIX: Indent-mode tokenizer puts INDENT directly after condition
            then_branch = self._parse_block_body()
        elif self._match(TokenType.COLON):
            if self._check(TokenType.INDENT):
                then_branch = self._parse_block_body()
            else:
                then_branch = []
                try:
                    stmt = self._parse_statement()
                    if stmt: then_branch.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        elif self._check(TokenType.LBRACE):
            then_branch = self._parse_block_body()
        else:
            then_branch = []
            try:
                stmt = self._parse_statement()
                if stmt: then_branch.append(stmt)
            except ParserError as e:
                self.errors.append(e)

        # Else branch
        else_branch = None
        if self._match(TokenType.ELIF):
            # elif (condition): body — treated as else { if (condition) { body } }
            elif_condition = self._parse_expression()
            elif_then = None
            if self._check(TokenType.INDENT):
                # BUG-026 FIX: Indent-mode tokenizer puts INDENT directly
                elif_then = self._parse_block_body()
            elif self._match(TokenType.COLON):
                if self._check(TokenType.INDENT):
                    elif_then = self._parse_block_body()
                else:
                    elif_then = []
                    try:
                        stmt = self._parse_statement()
                        if stmt: elif_then.append(stmt)
                    except ParserError as e:
                        self.errors.append(e)
            elif self._check(TokenType.LBRACE):
                elif_then = self._parse_block_body()
            else:
                elif_then = []
                try:
                    stmt = self._parse_statement()
                    if stmt: elif_then.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
            # Recursively parse more elif/else branches
            elif_loc = elif_condition.location if hasattr(elif_condition, 'location') else condition.location
            nested_if = IfStatementNode(elif_condition, elif_then, None, elif_loc)
            # Check for more elif or else after this elif
            if self._check(TokenType.ELIF) or self._check(TokenType.ELSE):
                nested_if = self._parse_elif_chain(nested_if)
            else_branch = [nested_if]
        elif self._match(TokenType.ELSE):
            # Support `else if condition { ... }` as well as `else { ... }`
            if self._check(TokenType.IF):
                # else if => consume IF, then parse as a nested IfStatementNode
                # (_parse_if_statement expects IF to have been consumed by caller)
                self._advance()  # consume IF
                else_branch = self._parse_if_statement()
            elif self._check(TokenType.INDENT):
                # BUG-026 FIX: Indent-mode tokenizer puts INDENT directly
                else_branch = self._parse_block_body()
            elif self._match(TokenType.COLON):
                if self._check(TokenType.INDENT):
                    else_branch = self._parse_block_body()
                else:
                    else_branch = []
                    try:
                        stmt = self._parse_statement()
                        if stmt: else_branch.append(stmt)
                    except ParserError as e:
                        self.errors.append(e)
            elif self._check(TokenType.LBRACE):
                else_branch = self._parse_block_body()
            else:
                else_branch = []
                try:
                    stmt = self._parse_statement()
                    if stmt: else_branch.append(stmt)
                except ParserError as e:
                    self.errors.append(e)

        location = condition.location
        return IfStatementNode(condition, then_branch, else_branch, location)

    def _parse_if_expression(self) -> ASTNode:
        """NOO-3455: `if cond { expr } else { expr }` als expressie (ternary-desugar).

        Aanroeper heeft gecheckt dat de huidige token IF is. Elke tak is een
        verplichte `{ expr }` (een expressie, geen statementlijst); `else if`
        wordt recursief een genest if-expressie. Het resultaat is een
        TernaryExpressionNode zodat NIR/c-codegen de select-route nemen.
        """
        if_token = self._peek()
        location = if_token.location if if_token else SourceLocation(self.filename, 0, 0, 0)
        self._advance()  # consume IF
        condition = self._parse_expression()
        if condition is None:
            raise self._create_parser_error(
                ErrorCode.EXPECTED_EXPRESSION,
                "Expected condition after 'if' in if-expression",
                location,
            )
        self._consume(TokenType.LBRACE, "Expected '{' after if-expression condition")
        then_expr = self._parse_expression()
        if then_expr is None:
            raise self._create_parser_error(
                ErrorCode.EXPECTED_EXPRESSION,
                "Expected expression in if-expression 'then' block",
                self._previous().location,
            )
        self._consume(TokenType.RBRACE, "Expected '}' after if-expression 'then' block")
        self._consume(TokenType.ELSE, "Expected 'else' in if-expression (both branches are required)")
        if self._check(TokenType.IF):
            else_expr = self._parse_if_expression()
        else:
            self._consume(TokenType.LBRACE, "Expected '{' after 'else' in if-expression")
            else_expr = self._parse_expression()
            if else_expr is None:
                raise self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression in if-expression 'else' block",
                    self._previous().location,
                )
            self._consume(TokenType.RBRACE, "Expected '}' after if-expression 'else' block")
        return TernaryExpressionNode(condition, then_expr, else_expr, location)

    def _parse_elif_chain(self, current_if: 'IfStatementNode') -> 'IfStatementNode':
        """Parse trailing elif/else branches after an initial elif.
        
        Each elif becomes a nested IfStatementNode in the else_branch:
          if A: ...  elif B: ...  elif C: ...  else: ...
        becomes:
          IfStatementNode(A, then_a, [IfStatementNode(B, then_b, [IfStatementNode(C, then_c, else_d)])])
        """
        if self._match(TokenType.ELIF):
            elif_condition = self._parse_expression()
            elif_then = None
            if self._check(TokenType.INDENT):
                # BUG-026 FIX: Indent-mode tokenizer puts INDENT directly
                elif_then = self._parse_block_body()
            elif self._match(TokenType.COLON):
                if self._check(TokenType.INDENT):
                    elif_then = self._parse_block_body()
                else:
                    elif_then = []
                    try:
                        stmt = self._parse_statement()
                        if stmt: elif_then.append(stmt)
                    except ParserError as e:
                        self.errors.append(e)
            elif self._check(TokenType.LBRACE):
                elif_then = self._parse_block_body()
            else:
                elif_then = []
                try:
                    stmt = self._parse_statement()
                    if stmt: elif_then.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
            elif_loc = elif_condition.location if hasattr(elif_condition, 'location') else current_if.location
            nested = IfStatementNode(elif_condition, elif_then, None, elif_loc)
            nested = self._parse_elif_chain(nested)
            current_if.else_branch = [nested]
        elif self._match(TokenType.ELSE):
            if self._check(TokenType.IF):
                self._advance()
                current_if.else_branch = [self._parse_if_statement()]
            elif self._check(TokenType.ELIF):
                # else elif (unusual but handle it)
                nested = IfStatementNode(None, None, None, current_if.location)
                nested = self._parse_elif_chain(nested)
                current_if.else_branch = [nested]
            elif self._match(TokenType.COLON):
                if self._check(TokenType.INDENT):
                    current_if.else_branch = self._parse_block_body()
                else:
                    current_if.else_branch = []
                    try:
                        stmt = self._parse_statement()
                        if stmt: current_if.else_branch.append(stmt)
                    except ParserError as e:
                        self.errors.append(e)
            elif self._check(TokenType.LBRACE):
                current_if.else_branch = self._parse_block_body()
            else:
                current_if.else_branch = []
                try:
                    stmt = self._parse_statement()
                    if stmt: current_if.else_branch.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        return current_if

    def _parse_while_statement(self) -> Optional[ASTNode]:
        """Parse while statement: while condition { body }"""
        # Get the location of the 'while' keyword for error reporting
        while_token = self._previous()
        while_location = while_token.location if while_token else SourceLocation(self.filename, 0, 0, 0)
        
        # Condition
        condition = self._parse_expression()
        
        # SILENT FAILURE FIX: Check if condition is missing
        if condition is None:
            error = self._create_parser_error(
                ErrorCode.EXPECTED_EXPRESSION,
                "Expected condition after 'while'",
                while_location,
                [
                    ErrorSuggestion(
                    message="Add a condition expression after 'while' (e.g., while x > 0)",
                        confidence=0.95
                    )
                ]
            )
            raise error

        # Body - support { }, : INDENT, INDENT (no colon), or inline
        if self._match(TokenType.COLON):
            if self._check(TokenType.INDENT):
                body = self._parse_block_body()
            else:
                body = []
                try:
                    stmt = self._parse_statement()
                    if stmt: body.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        elif self._check(TokenType.INDENT):
            # While without colon but with indented block (e.g. "while i < len\n    ...")
            body = self._parse_block_body()
        elif self._check(TokenType.LBRACE):
            body = self._parse_block_body()
        else:
            body = []
            try:
                stmt = self._parse_statement()
                if stmt: body.append(stmt)
            except ParserError as e:
                self.errors.append(e)

        location = condition.location
        return WhileStatementNode(condition, body, location)

    def _parse_loop_statement(self) -> Optional[ASTNode]:
        """Parse loop statement: loop { body } - infinite loop (equivalent to while true { body })"""
        loop_token = self._previous()
        loop_location = loop_token.location if loop_token else SourceLocation(self.filename, 0, 0, 0)

        # Body - support { }, : INDENT, or inline
        if self._match(TokenType.COLON):
            if self._check(TokenType.INDENT):
                body = self._parse_block_body()
            else:
                body = []
                try:
                    stmt = self._parse_statement()
                    if stmt: body.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        elif self._check(TokenType.LBRACE):
            body = self._parse_block_body()
        else:
            body = []
            try:
                stmt = self._parse_statement()
                if stmt: body.append(stmt)
            except ParserError as e:
                self.errors.append(e)

        return LoopStatementNode(body, loop_location)

    def _parse_for_statement(self) -> Optional[ASTNode]:
        """Parse for statement - supports both C-style and Python-style
        
        C-style: for (let i = 0; i < 10; i = i + 1) { body }
        Python-style: for item in items { body }
        """
        # Optional parentheses around for header
        has_paren = self._match(TokenType.LPAREN)
        
        # Check for Python-style for-in loop: for item in items { ... }
        # Look ahead to see if we have "identifier IN" pattern
        # Also accept keyword tokens (e.g., 'for def in items')
        current = self._peek()
        if current is not None and (current.type == TokenType.IDENTIFIER or
            current.type not in (TokenType.LET, TokenType.CONST, TokenType.SEMICOLON,
                TokenType.LBRACE, TokenType.COLON, TokenType.RPAREN, TokenType.EOF,
                TokenType.INDENT, TokenType.DEDENT, TokenType.NEWLINE, TokenType.LPAREN)):
            # Save position for lookahead
            saved_pos = self.position
            self._advance()  # consume identifier/keyword
            if self._check(TokenType.IN):
                # This is a Python-style for-in loop!
                self.position = saved_pos  # restore position
                return self._parse_for_in_statement(has_paren)
            self.position = saved_pos  # restore position

        # C-style for loop: for (init; cond; update) { body }
        # Parse initializer (e.g., "i: int = 0" or "let i: int = 0")
        initializer = None
        if not self._check(TokenType.SEMICOLON):
            # Check if it starts with 'let' keyword
            if self._check(TokenType.LET):
                # It's a let statement: "let i: int = 0"
                self._advance()  # Consume LET
                initializer = self._parse_let_statement()
            elif self._check(TokenType.IDENTIFIER):
                # Peek to see if it has type annotation
                if self._peek() and self._peek().type == TokenType.COLON:
                    # Parse: identifier : type = value
                    name_token = self._advance()  # Consume identifier
                    self._advance()  # Consume colon
                    type_token = self._consume_identifier_or_keyword("Expected type annotation")

                    # Optional value assignment
                    value = None
                    if self._match(TokenType.ASSIGN):
                        value = self._parse_expression()

                    location = name_token.location
                    initializer = LetStatementNode(name_token.value, type_token.value, value, location)
                else:
                    # It's a simple expression (assignment, etc.)
                    initializer = self._parse_expression()
            else:
                initializer = self._parse_expression()

        # Expect semicolon after initializer
        if self._check(TokenType.SEMICOLON):
            self._advance()  # Consume semicolon
        else:
            # Semicolon is optional for better error recovery
            pass

        # Parse condition (e.g., "i < 10")
        condition = None
        if not self._check(TokenType.SEMICOLON):
            condition = self._parse_expression()

        # Expect semicolon after condition
        if self._check(TokenType.SEMICOLON):
            self._advance()  # Consume semicolon
        else:
            # Semicolon is optional for better error recovery
            pass

        # Parse update (e.g., "i = i + 1")
        update = None
        if has_paren:
            # With parentheses, check for RPAREN before stopping
            if not self._check(TokenType.RPAREN):
                update = self._parse_expression()
            # Consume closing parenthesis
            self._consume(TokenType.RPAREN, "Expected ')' after for loop header")
        else:
            # Without parentheses, stop at LBRACE
            if not self._check(TokenType.LBRACE):
                update = self._parse_expression()

        # Parse body
        if self._match(TokenType.COLON):
            if self._check(TokenType.INDENT):
                body = self._parse_block_body()
            else:
                body = []
                try:
                    stmt = self._parse_statement()
                    if stmt: body.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        elif self._check(TokenType.LBRACE):
            body = self._parse_block_body()
        else:
            body = []

        location = initializer.location if initializer else SourceLocation("<input>", 0, 0, 0)
        return ForStatementNode(initializer, condition, update, body, location)

    def _parse_for_in_statement(self, has_paren: bool) -> Optional[ASTNode]:
        """Parse Python-style for-in loop: for item in items { body }
        
        This desugars to a C-style for loop internally for NIR compatibility.
        """
        # Parse loop variable: item (accepts keyword tokens like 'def', 'class', etc.)
        if self._check(TokenType.IDENTIFIER):
            var_token = self._advance()
        else:
            # Accept keyword tokens as loop variable names (e.g., 'for def in items')
            current = self._peek()
            if current is not None and current.type not in (
                TokenType.IN, TokenType.LBRACE, TokenType.COLON, TokenType.LPAREN,
                TokenType.RPAREN, TokenType.SEMICOLON, TokenType.EOF, TokenType.INDENT,
                TokenType.DEDENT, TokenType.NEWLINE, TokenType.ASSIGN,
            ):
                var_token = self._advance()
            else:
                var_token = self._consume_identifier_or_keyword("Expected loop variable name")
        var_name = var_token.value
        
        # Parse 'in' keyword
        self._consume(TokenType.IN, "Expected 'in' after loop variable")
        
        # Parse iterable expression: items
        iterable = self._parse_expression()
        
        # Close parenthesis if we opened one
        if has_paren:
            self._consume(TokenType.RPAREN, "Expected ')' after for-in header")
        
        # Parse body
        if self._match(TokenType.COLON):
            if self._check(TokenType.INDENT):
                body = self._parse_block_body()
            else:
                body = []
                try:
                    stmt = self._parse_statement()
                    if stmt: body.append(stmt)
                except ParserError as e:
                    self.errors.append(e)
        elif self._check(TokenType.LBRACE):
            body = self._parse_block_body()
        else:
            body = []
        
        location = var_token.location
        return ForInStatementNode(var_name, iterable, body, location)

    def _parse_return_statement(self) -> Optional[ASTNode]:
        """Parse return statement: return value

        internal-ref FIX: bare `return` op een eigen regel (brace-stijl, geen
        NEWLINE/DEDENT tokens) mag de expressie op de VOLGENDE regel niet
        fuseren tot `return <volgende expressie>`. De tokenizer emit geen
        NEWLINE tokens, dus de bestaande checks (SEMILAR/RBRACE/DEDENT/
        NEWLINE/EOF) zien het verschil niet. Vergelijk daarom het
        regelnummer: als de eerstvolgende token op een andere regel staat
        dan de `return`-token, is de return bare.
        Bewezen vormen die dit braken:
          return
          print_str("y")     <- werd value van de return (fn-def verdween!)
        """
        value = None
        if not self._check(TokenType.SEMICOLON) and not self._check(TokenType.RBRACE) and not self._check(TokenType.DEDENT) and not self._check(TokenType.NEWLINE) and not self._check(TokenType.EOF):
            # internal-ref: regelnummer-check — bare return op eigen regel
            _ret_tok = self._previous()  # de zojuist geconsumeerde 'return'
            _next_tok = self._peek()
            _ret_line = getattr(getattr(_ret_tok, 'location', None), 'line', None)
            _next_line = getattr(getattr(_next_tok, 'location', None), 'line', None)
            _same_line = (_ret_line is None or _next_line is None or _ret_line == _next_line)
            if _same_line:
                value = self._parse_expression()

        self._match(TokenType.SEMICOLON)

        location = self._previous().location if self._previous() else SourceLocation(self.filename, 0, 0, 0)
        return ReturnStatementNode(value, location)

    def _parse_import_statement(self) -> Optional[ASTNode]:
        """Parse import statement: import module [as alias]"""
        module_token = self._consume(TokenType.IDENTIFIER, "Expected module name")
        module = module_token.value

        # Dotted access
        while self._match(TokenType.DOT):
            next_token = self._consume(TokenType.IDENTIFIER, "Expected identifier after '.'")
            module += "." + next_token.value

        # Optional alias
        alias = None
        if self._match(TokenType.AS):
            alias_token = self._consume(TokenType.IDENTIFIER, "Expected alias")
            alias = alias_token.value

        self._match(TokenType.SEMICOLON)

        location = module_token.location
        return ImportStatementNode(module, alias, location)

    def _parse_foreign_import_statement(self) -> Optional[ASTNode]:
        """Parse foreign import statement: foreign language "path" as alias
        
        Examples:
            foreign python "utils.py" as py_utils
            foreign js "lib.js" as js_lib
            foreign rust "native.rs" as rust_lib
        """
        # Parse language identifier (python, js, rust, go, c, etc.)
        language_token = self._consume(TokenType.IDENTIFIER, "Expected language identifier (python, js, rust, etc.)")
        language = language_token.value.lower()
        
        # Supported languages
        supported_languages = ['python', 'py', 'js', 'javascript', 'typescript', 'ts', 
                               'rust', 'go', 'c', 'cpp', 'ruby', 'java']
        
        if language not in supported_languages:
            self.warning(f"Language '{language}' may not be fully supported. Supported: {', '.join(supported_languages)}", 
                        language_token.location)
        
        # Parse module path (string literal)
        path_token = self._consume(TokenType.STRING, "Expected module path as string literal")
        module_path = path_token.value
        
        # Parse alias (required for foreign imports)
        if not self._match(TokenType.AS):
            self.error("Foreign imports require an alias (use 'as alias_name')")
            alias = f"foreign_{language}"
        else:
            alias_token = self._consume(TokenType.IDENTIFIER, "Expected alias name after 'as'")
            alias = alias_token.value
        
        # Optional semicolon
        self._match(TokenType.SEMICOLON)
        
        location = language_token.location
        return ForeignImportStatementNode(language, module_path, alias, location)

    def _parse_class_definition(self) -> Optional[ASTNode]:
        """Parse class definition: class Name [extends Super] { members }"""
        # Name
        name_token = self._consume(TokenType.IDENTIFIER, "Expected class name")
        name = name_token.value

        # Optional superclass
        superclass = None
        if self._match(TokenType.EXTENDS):
            super_token = self._consume(TokenType.IDENTIFIER, "Expected superclass name")
            superclass = super_token.value

        # Members
        self._consume(TokenType.LBRACE, "Expected '{' before class body")
        members = []

        while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
            # NOO-3455: Python-vorm veld in class-body: `dim: int` (naam, colon,
            # type, geen `=`). Zelfde StructFieldNode als een struct-veld.
            if self._check(TokenType.IDENTIFIER) and self._peek_next() is not None \
                    and self._peek_next().type == TokenType.COLON:
                saved_pos = self.position
                fname_tok = self._advance() or self.tokens[saved_pos]
                self._advance()  # ':'
                ftype = self._parse_type_annotation()
                if ftype and not self._check(TokenType.ASSIGN):
                    members.append(StructFieldNode(fname_tok.value, ftype, fname_tok.location))
                    continue
                self.position = saved_pos
            try:
                stmt = self._parse_statement()
                if stmt is not None:
                    members.append(stmt)
            except ParserError as e:
                self.errors.append(e)
                self._synchronize()

            if self._check(TokenType.EOF):
                break

        self._consume(TokenType.RBRACE, "Expected '}' after class body")

        location = name_token.location
        return ClassDefinitionNode(name, superclass, members, location)

    def _parse_type_alias(self) -> Optional[ASTNode]:
        """Parse type alias: type Name = struct { ... } or type Name = OtherType"""
        name_token = self._consume(TokenType.IDENTIFIER, "Expected type name after 'type'")
        name = name_token.value

        if not self._match(TokenType.ASSIGN):
            # type Name without = is just a forward declaration, skip it
            return None

        # type Name = struct { ... }
        if self._match(TokenType.STRUCT):
            # Re-use struct field parsing: name is already set, parse { fields }
            self._consume(TokenType.LBRACE, "Expected '{' after 'struct' in type alias")
            fields = []
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                if self._match(TokenType.NEWLINE):
                    continue

                # Accept IDENTIFIER and keyword tokens as field names
                _kw_types = {TokenType.IDENTIFIER, TokenType.TYPE, TokenType.IN, TokenType.MATCH,
                    TokenType.FOR, TokenType.FN, TokenType.TRUE, TokenType.FALSE, TokenType.RETURN,
                    TokenType.IF, TokenType.ELSE, TokenType.WHILE, TokenType.TRAIN, TokenType.IMPORT, TokenType.MODEL,
                    TokenType.PRIV}  # internal-ref: 'priv' als veldnaam mag
                # internal-ref: optional 'priv' field modifier (same disambiguation
                # as _parse_struct_definition: bare 'priv' = field name).
                _alias_field_is_priv = False
                if self._check(TokenType.PRIV):
                    _peek = self._peek_next()
                    if _peek is not None and _peek.type == TokenType.IDENTIFIER:
                        self._advance()  # consume 'priv' modifier
                        _alias_field_is_priv = True
                if any(self._check(kt) for kt in _kw_types):
                    field_name_token = self._advance()
                else:
                    field_name_token = self._consume_identifier_or_keyword("Expected field name")
                field_name = field_name_token.value

                field_type = None
                if self._match(TokenType.COLON):
                    # Check for pointer type: *Type
                    ptr_prefix = ""
                    while self._match(TokenType.MULTIPLY):
                        ptr_prefix += "*"
                    while self._match(TokenType.POWER):
                        ptr_prefix += "**"
                    while self._match(TokenType.CARET):
                        ptr_prefix += "^"
                    # Check for array type: [Type]
                    if self._match(TokenType.LBRACKET):
                        inner_type_token = self._consume(TokenType.IDENTIFIER, "Expected type name in array type")
                        inner_type = inner_type_token.value
                        # NOO-3455: suffix-pointer in array-elementtype (`children: [TreeNode*]`, tree.nc)
                        _stars = 0
                        while self._match(TokenType.MULTIPLY):
                            _stars += 1
                        if _stars:
                            inner_type = "*" * _stars + inner_type
                        self._consume(TokenType.RBRACKET, "Expected ']' after array element type")
                        field_type = f"{ptr_prefix}[{inner_type}]"
                    else:
                        type_token = self._consume_identifier_or_keyword("Expected type annotation")
                        field_type = f"{ptr_prefix}{type_token.value}"
                        # internal-ref: fn-type-signature `fn(T1, T2) -> Ret` als veldtype
                        # (zelfde hook als _parse_struct_definition; async_runtime.nc
                        # gebruikt `type X = struct { cb: fn(...) -> void }`).
                        if field_type == "fn":
                            sig = self._try_parse_fn_type_signature()
                            if sig is not None:
                                field_type = sig
                        # internal-ref (F4, NC_RELPTR): `rel T<N>`-veld bij vlag AAN.
                        if self._relptr_enabled() and field_type == "rel":
                            field_type = self._parse_rel_field_width() or field_type
                        # Generic types: <T>
                        if self._match(TokenType.LT):
                            generic_parts = [field_type, "<"]
                            while not self._check(TokenType.GT) and not self._check(TokenType.EOF):
                                if self._match(TokenType.IDENTIFIER):
                                    generic_parts.append(self._previous().value)
                                elif self._match(TokenType.COMMA):
                                    generic_parts.append(",")
                                else:
                                    break
                            if self._match(TokenType.GT):
                                generic_parts.append(">")
                            field_type = "".join(generic_parts)

                fields.append(StructFieldNode(field_name, field_type, field_name_token.location, is_priv=_alias_field_is_priv))
                self._match(TokenType.COMMA)
                if self._check(TokenType.EOF):
                    break

            self._consume(TokenType.RBRACE, "Expected '}' after type alias struct body")
            return StructDefinitionNode(name, fields, name_token.location)

        # type Name = enum { ... }
        if self._match(TokenType.ENUM):
            self._consume(TokenType.LBRACE, "Expected '{' after 'enum' in type alias")
            variants = []
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                if self._match(TokenType.NEWLINE):
                    continue
                variant_token = self._consume_identifier_or_keyword("Expected variant name")
                variant_value = None
                if self._match(TokenType.ASSIGN):
                    variant_value = self._parse_expression()
                # internal-ref (F1): payload-vorm ook in type-alias-enums
                payload_types = self._try_parse_enum_payload()
                variants.append(EnumVariantNode(variant_token.value, variant_value, variant_token.location, payload_types=payload_types))
                self._match(TokenType.COMMA)
                if self._check(TokenType.EOF):
                    break
            self._consume(TokenType.RBRACE, "Expected '}' after type alias enum body")
            return EnumDefinitionNode(name, variants, name_token.location)

        # NOO-3455: type Name = *OtherType / **OtherType (pointer-alias, llvm_generator.nc
        # `type LLVMType = *int8`). Zonder deze tak viel `*int8` door naar de
        # expressie-parser: `int8` als identifier in unary-positie -> strict-fout.
        if self._check(TokenType.MULTIPLY) or self._check(TokenType.POWER) or self._check(TokenType.CARET):
            while self._match(TokenType.MULTIPLY) or self._match(TokenType.POWER) or self._match(TokenType.CARET):
                pass
            self._consume(TokenType.IDENTIFIER, "Expected type name after '*' in type alias")
            return None

        # type Name = OtherType (simple alias, skip for now - just consume the identifier)
        if self._check(TokenType.IDENTIFIER):
            # Skip the aliased type name - we just treat this as documentation
            self._advance()
            return None

        # type Name = fn(params) -> ReturnType (function type alias, skip)
        if self._match(TokenType.FN):
            # internal-ref: lexer emits no NEWLINE tokens, so "consume until
            # newline" ate the ENTIRE rest of the file (silent AST truncation:
            # everything after the alias, incl. fn main, disappeared -> link
            # error undefined _noodle_main). Fix: consume the fn keyword plus
            # the parenthesized parameter list by balance, then the optional
            # -> ReturnType tail.
            if self._match(TokenType.LPAREN):
                depth = 1
                while depth > 0 and not self._check(TokenType.EOF) and self.position < len(self.tokens):
                    if self._check(TokenType.LPAREN):
                        depth += 1
                    elif self._check(TokenType.RPAREN):
                        depth -= 1
                    self._advance()
            if self._match(TokenType.ARROW):
                while self._match(TokenType.MULTIPLY) or self._match(TokenType.POWER):
                    pass
                self._consume_identifier_or_keyword("Expected return type after '->' in fn type alias")
            return None

        return None

    def _parse_struct_definition(self) -> Optional[ASTNode]:
        """Parse struct definition: struct Name { field: type, field: type, ... }"""
        # Get name
        name_token = self._consume(TokenType.IDENTIFIER, "Expected struct name")
        name = name_token.value

        # Fields - accept both { } and : INDENT/DEDENT syntax and bare INDENT
        if self._check(TokenType.COLON):
            # Colon+indent syntax: struct Name:\n    field: type\n
            self._advance()  # Consume COLON
            self._match(TokenType.NEWLINE)  # Skip newline
            self._match(TokenType.INDENT)   # Consume INDENT
            closing = TokenType.DEDENT
        elif self._check(TokenType.INDENT):
            # Bare indent syntax: struct Name\n    field: type\n
            self._advance()  # Consume INDENT
            closing = TokenType.DEDENT
        else:
            self._consume(TokenType.LBRACE, "Expected '{' before struct body")
            closing = TokenType.RBRACE
        fields = []

        while not self._check(closing) and not self._check(TokenType.EOF):
            # Skip newlines
            if self._match(TokenType.NEWLINE):
                continue

            # internal-ref: optional 'priv' field modifier. Disambiguation:
            # 'priv' followed by IDENTIFIER (then ':') = modifier; a bare
            # 'priv' is a field NAMED 'priv' (legacy compat).
            field_is_priv = False
            if self._check(TokenType.PRIV):
                _peek = self._peek_next()
                if _peek is not None and _peek.type == TokenType.IDENTIFIER:
                    self._advance()  # consume 'priv' modifier
                    field_is_priv = True

            # Parse field: name: type
            # Accept IDENTIFIER and keyword tokens as field names
            # (internal-ref: PRIV als veldnaam mag — alleen 'priv <ident>' is modifier)
            if self._check(TokenType.IDENTIFIER) or self._check(TokenType.TYPE) or self._check(TokenType.IN) or self._check(TokenType.MATCH) or self._check(TokenType.FOR) or self._check(TokenType.FN) or self._check(TokenType.TRUE) or self._check(TokenType.FALSE) or self._check(TokenType.RETURN) or self._check(TokenType.IF) or self._check(TokenType.ELSE) or self._check(TokenType.WHILE) or self._check(TokenType.TRAIN) or self._check(TokenType.IMPORT) or self._check(TokenType.MODEL) or self._check(TokenType.PRIV):
                field_name_token = self._advance()
            else:
                field_name_token = self._consume_identifier_or_keyword("Expected field name")
            field_name = field_name_token.value

            field_type = None
            if self._match(TokenType.COLON):
                # Check for array type: [Type]
                if self._match(TokenType.LBRACKET):
                    inner_type_token = self._consume(TokenType.IDENTIFIER, "Expected type name in array type")
                    inner_type = inner_type_token.value
                    # Support nested generics inside array: [Map<string, int>]
                    if self._match(TokenType.LT):
                        # NOO-3455: diepte-bewust (nested generics + `>>`)
                        inner_type = inner_type + "<" + self._collect_nested_generic()
                    # NOO-3455: suffix-pointer in array-elementtype (`children: [TreeNode*]`, tree.nc)
                    _stars = 0
                    while self._match(TokenType.MULTIPLY):
                        _stars += 1
                    if _stars:
                        inner_type = "*" * _stars + inner_type
                    self._consume(TokenType.RBRACKET, "Expected ']' after array element type")
                    field_type = f"[{inner_type}]"
                else:
                    # internal-ref FIX: Handle pointer prefix (* or ^) before type name.
                    # Previously, `items: *Item` was parsed as `items: Item` with
                    # the `*` left in the token stream, creating a phantom field.
                    ptr_prefix = ""
                    while self._match(TokenType.MULTIPLY):
                        ptr_prefix += "*"
                    while self._match(TokenType.POWER):
                        ptr_prefix += "**"
                    while self._match(TokenType.CARET):
                        ptr_prefix += "^"
                    # Parse type - support generic types like Array<i32>, Map<string, int>
                    type_token = self._consume_identifier_or_keyword("Expected type annotation")
                    field_type = ptr_prefix + type_token.value
                    # internal-ref: fn-type-signature `fn(T1, T2) -> Ret` als veldtype
                    if field_type == "fn":
                        sig = self._try_parse_fn_type_signature()
                        if sig is not None:
                            field_type = sig
                    # internal-ref (F4, NC_RELPTR): `rel T<N>`-veld bij vlag AAN.
                    if self._relptr_enabled() and field_type == "rel":
                        field_type = self._parse_rel_field_width() or field_type
                    
                    # Check for generic parameters: <Type, Type, ...>
                    if self._match(TokenType.LT):
                        # NOO-3455: diepte-bewust (List<Dict<string, TypeInfo>>)
                        field_type = field_type + "<" + self._collect_nested_generic()

                # NOO-3455: array-suffixes Type[] / Type[N] / Type[N;] na het
                # eigenlijke type — vaste grootte is declaratief -> "[]".
                while self._check(TokenType.LBRACKET):
                    self._advance()
                    if self._match(TokenType.NUMBER):
                        self._match(TokenType.SEMICOLON)
                    if self._match(TokenType.RBRACKET):
                        field_type = (field_type or "int") + "[]"
                    else:
                        break

            fields.append(StructFieldNode(field_name, field_type, field_name_token.location, is_priv=field_is_priv))

            # Optional comma between fields
            self._match(TokenType.COMMA)

            if self._check(TokenType.EOF):
                break

        if closing == TokenType.DEDENT:
            self._match(TokenType.DEDENT)
        else:
            self._consume(TokenType.RBRACE, "Expected '}' after struct body")

        location = name_token.location
        return StructDefinitionNode(name, fields, location)

    def _try_parse_enum_payload(self) -> Optional[list]:
        """internal-ref (F1, NC_ENUM_PACK): parseer `(...)`-payload na een enum-variantnaam.

        Vorm: VARIANT(t1, t2, ...) of VARIANT() — geeft lijst type-naam-strings
        (ongebruikte generieke params zoals T blijven gewoon strings). Geen
        haakjes: None (gewone variant, gedrag ongewijzigd). Valt terug (None)
        als de haakjes niet aan het identifier-patroon voldoen.
        """
        # internal-ref: alléén actief bij NC_ENUM_PACK=1. Bij vlag UIT NIET de
        # tokens eten: de klassieke loop maakt dan dezelfde rommel-varianten
        # ("(", "i64", ")") als voorheen -> AST en C-output byte-identiek.
        import os as _os
        if _os.environ.get("NC_ENUM_PACK", "0") != "1":
            return None
        if not self._check(TokenType.LPAREN):
            return None
        saved = self.position
        self._advance()  # consume '('
        types = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            if self._match(TokenType.NEWLINE):
                continue
            if self._check(TokenType.IDENTIFIER):
                tok = self._advance()
                types.append(tok.value)
            else:
                # geen identifier-patroon: backoff (behoud legacy-gedrag)
                self.position = saved
                return None
            if not self._match(TokenType.COMMA) and not self._check(TokenType.RPAREN):
                self.position = saved
                return None
        if not self._match(TokenType.RPAREN):
            self.position = saved
            return None
        return types

    def _parse_enum_definition(self) -> Optional[ASTNode]:
        """Parse enum definition: enum Name { VARIANT1, VARIANT2 = value, ... }"""
        # Get name
        name_token = self._consume(TokenType.IDENTIFIER, "Expected enum name")
        name = name_token.value

        # Variants
        self._consume(TokenType.LBRACE, "Expected '{' before enum body")
        variants = []

        while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
            # Skip newlines
            if self._match(TokenType.NEWLINE):
                continue

            # Parse variant name
            variant_name_token = self._consume_identifier_or_keyword("Expected variant name")
            variant_name = variant_name_token.value

            # Optional associated value: VARIANT = value
            variant_value = None
            if self._match(TokenType.ASSIGN):
                # Parse the value (number, string, or identifier)
                if self._check(TokenType.NUMBER):
                    value_token = self._advance()
                    variant_value = value_token.value
                elif self._check(TokenType.STRING):
                    value_token = self._advance()
                    variant_value = value_token.value
                elif self._check(TokenType.IDENTIFIER):
                    value_token = self._advance()
                    variant_value = value_token.value
                else:
                    self._error("Expected value after '=' in enum variant")

            # internal-ref (F1, NC_ENUM_PACK): payload-vorm VARIANT(t1, t2, ...)
            # Haalt type-namen uit de haakjes; de converter beslist (achter
            # de vlag) of dit een tagged layout wordt. Bij vlag UIT zijn
            # deze varianten nog steeds doorzoekbare rommel zoals voorheen
            # (gedrag ongewijzigd: _register_enums negeert ze niet-extra).
            payload_types = self._try_parse_enum_payload()
            variants.append(EnumVariantNode(variant_name, variant_value, variant_name_token.location, payload_types=payload_types))

            # Optional comma between variants
            self._match(TokenType.COMMA)

            if self._check(TokenType.EOF):
                break

        self._consume(TokenType.RBRACE, "Expected '}' after enum body")

        location = name_token.location
        return EnumDefinitionNode(name, variants, location)

    def _parse_impl_block(self) -> Optional[ASTNode]:
        """Parse impl block with trait impl support.
        
        Handles two forms:
        1. impl TypeName { fn method(...) { ... } }           -> ImplBlockNode
        2. impl TraitName for TypeName { fn method(...) { ... } } -> TraitImplNode
        """
        # Get first name (could be target type or trait name)
        name_token = self._consume(TokenType.IDENTIFIER, "Expected type name after 'impl'")
        first_name = name_token.value

        # Check for trait impl pattern: impl TraitName for TypeName { ... }
        if self._check(TokenType.FOR):
            self._advance()  # consume 'for'
            target_token = self._consume(TokenType.IDENTIFIER, "Expected target type name after 'for'")
            target_name = target_token.value
            
            # Parse block body
            if self._check(TokenType.INDENT):
                self._advance()
                closing = TokenType.DEDENT
            else:
                self._consume(TokenType.LBRACE, "Expected '{' after trait impl target type name")
                closing = TokenType.RBRACE
            
            methods = []
            while not self._check(closing) and not self._check(TokenType.EOF):
                if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                    continue
                if self._match(TokenType.DEDENT) and closing == TokenType.DEDENT:
                    break
                if self._match(TokenType.DEDENT):
                    continue
                
                if self._match(TokenType.FN) or self._match(TokenType.DEF):
                    method = self._parse_function_definition_with_impl(target_name)
                    if method:
                        methods.append(method)
                else:
                    self._advance()
            
            if closing == TokenType.DEDENT:
                self._match(TokenType.DEDENT)
            else:
                self._consume(TokenType.RBRACE, "Expected '}' after trait impl body")
            
            location = name_token.location
            return TraitImplNode(first_name, target_name, methods, location)
        
        # Regular impl block: impl TypeName { ... }
        target_name = first_name
        
        # Parse block body - accept both { } and INDENT/DEDENT syntax
        if self._check(TokenType.INDENT):
            self._advance()  # Consume INDENT
            closing = TokenType.DEDENT
        else:
            self._consume(TokenType.LBRACE, "Expected '{' after impl type name")
            closing = TokenType.RBRACE
        methods = []

        while not self._check(closing) and not self._check(TokenType.EOF):
            # Skip newlines and whitespace
            if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                continue
            if self._match(TokenType.DEDENT) and closing == TokenType.DEDENT:
                break
            if self._match(TokenType.DEDENT):
                continue

            # Each method must start with 'fn' or 'def'
            if self._match(TokenType.FN) or self._match(TokenType.DEF):
                method = self._parse_function_definition_with_impl(target_name)
                if method:
                    methods.append(method)
            else:
                # Skip unexpected tokens inside impl block
                self._advance()

        if closing == TokenType.DEDENT:
            self._match(TokenType.DEDENT)
        else:
            self._consume(TokenType.RBRACE, "Expected '}' after impl body")

        location = name_token.location
        return ImplBlockNode(target_name, methods, location)

    def _parse_trait_definition(self) -> Optional[ASTNode]:
        """Parse trait definition: trait Name { fn method1(params); fn method2(params) -> RetType; }
        
        Each method is a signature-only declaration (no body in Phase 1).
        Produces a TraitDefinitionNode containing TraitMethodSignatureNodes.
        """
        # Get trait name
        name_token = self._consume(TokenType.IDENTIFIER, "Expected trait name after 'trait'")
        trait_name = name_token.value
        
        # Parse block body - accept both { } and INDENT/DEDENT syntax
        if self._check(TokenType.INDENT):
            self._advance()
            closing = TokenType.DEDENT
        else:
            self._consume(TokenType.LBRACE, "Expected '{' after trait name")
            closing = TokenType.RBRACE
        
        methods = []
        
        while not self._check(closing) and not self._check(TokenType.EOF):
            # Skip newlines and whitespace
            if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                continue
            if self._match(TokenType.DEDENT) and closing == TokenType.DEDENT:
                break
            if self._match(TokenType.DEDENT):
                continue
            
            # Each method signature must start with 'fn' or 'def'
            if self._match(TokenType.FN) or self._match(TokenType.DEF):
                method = self._parse_trait_method_signature()
                if method:
                    methods.append(method)
            else:
                # Skip unexpected tokens inside trait body
                self._advance()
        
        if closing == TokenType.DEDENT:
            self._match(TokenType.DEDENT)
        else:
            self._consume(TokenType.RBRACE, "Expected '}' after trait body")
        
        location = name_token.location
        return TraitDefinitionNode(trait_name, methods, location)
    
    def _parse_trait_method_signature(self) -> Optional[TraitMethodSignatureNode]:
        """Parse a single trait method signature: fn name(params) (-> type)? (;)?
        
        In Phase 1, method bodies are not supported (has_body=False).
        Phase 2 will add optional default method bodies.
        """
        # Get method name
        name_token = self._consume_identifier_or_keyword("Expected method name in trait")
        method_name = name_token.value
        
        # Parse parameters
        self._consume(TokenType.LPAREN, "Expected '(' after trait method name")
        params = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            # Handle 'mut' keyword before parameter name
            if self._check(TokenType.MUT):
                self._advance()  # consume 'mut'
            if self._check(TokenType.IDENTIFIER) and self._peek().value == 'self':
                self._advance()  # consume 'self'
                param_type = 'Self'
                params.append({'name': 'self', 'type': param_type})
                self._match(TokenType.COMMA)
                continue
            
            param_name = self._consume_identifier_or_keyword("Expected parameter name")
            param_type = None
            if self._match(TokenType.COLON):
                param_type = self._parse_type_annotation()
                if param_type is None and self._check(TokenType.IDENTIFIER):
                    param_type = self._peek().value
                    self._advance()
            
            params.append({'name': param_name.value, 'type': param_type})
            self._match(TokenType.COMMA)
        
        self._consume(TokenType.RPAREN, "Expected ')' after trait method parameters")
        
        # Optional return type
        return_type = None
        if self._match(TokenType.ARROW):
            return_type = self._parse_type_annotation()
            if return_type is None and self._check(TokenType.IDENTIFIER):
                return_type = self._peek().value
                self._advance()
        
        # Optional semicolon (common in trait signatures)
        self._match(TokenType.SEMICOLON)
        
        location = name_token.location
        return TraitMethodSignatureNode(method_name, params, return_type, False, None, location)

    def _parse_function_definition_with_impl(self, impl_target: str) -> Optional['FunctionDefinitionNode']:
        """Parse a function definition that belongs to an impl block.
        
        Same as _parse_function_definition but sets impl_target on the resulting node.
        """
        # Get name
        name_token = self._consume_identifier_or_keyword("Expected method name")
        name = name_token.value

        # Generic parameters: fn foo<T>(...) inside impl block
        generic_params, trait_bounds = self._consume_generic_params()
        if generic_params:
            name = name + generic_params

        # Parameters
        self._consume(TokenType.LPAREN, "Expected '(' after method name")
        parameters = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            # Handle 'mut' keyword before parameter name (e.g., mut self, mut x)
            if self._check(TokenType.MUT):
                self._advance()  # consume 'mut'
            param_name = self._consume_identifier_or_keyword("Expected parameter name")
            param_type = None
            if self._match(TokenType.COLON):
                param_type = self._parse_type_annotation()
                if param_type is None:
                    if self._check(TokenType.IDENTIFIER):
                        type_token = self._previous()
                        param_type = type_token.value

            # Default value: param: type = expr
            default_val = None
            if self._match(TokenType.ASSIGN):
                default_val = self._parse_expression()
            parameters.append(ParameterNode(param_name.value, param_type, param_name.location, default_val))

            if not self._match(TokenType.COMMA):
                break

        self._consume(TokenType.RPAREN, "Expected ')' after parameters")

        # Optional return type
        return_type = None
        if self._match(TokenType.COLON) or self._match(TokenType.ARROW):
            type_str = ""
            while self._match(TokenType.MULTIPLY):
                type_str += "*"
            while self._match(TokenType.POWER):
                type_str += "**"
            while self._match(TokenType.CARET):
                type_str += "^"
            # Handle array return type: [Type]
            if self._check(TokenType.LBRACKET):
                self._advance()  # consume [
                inner = ""
                if self._check(TokenType.IDENTIFIER):
                    inner = self._advance().value
                self._consume(TokenType.RBRACKET, "Expected ] in array type")
                type_str += f"[{inner}]"
            else:
                type_token=self._consume_identifier_or_keyword("Expected return type")
                type_str += type_token.value
            # Handle optional type: Type?
            if self._check(TokenType.OPTIONAL):
                self._advance()
                type_str += "?"
            return_type = type_str

        # Parse body - same logic as _parse_function_definition
        body = []
        if self._match(TokenType.FAT_ARROW):
            expr = self._parse_expression()
            body = [ExpressionStatementNode(expr, expr.location)]
            self._match(TokenType.SEMICOLON)
        elif self._check(TokenType.INDENT):
            self._advance()
            body = []
            while not self._check(TokenType.DEDENT) and not self._check(TokenType.EOF):
                if self._match(TokenType.NEWLINE):
                    continue
                stmt = self._parse_statement()
                if stmt:
                    body.append(stmt)
            self._match(TokenType.DEDENT)
        else:
            self._consume(TokenType.LBRACE, "Expected '{' or INDENT before method body")
            body = []
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                old_pos = self.position
                if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                    continue
                try:
                    stmt = self._parse_statement()
                    if stmt is not None:
                        body.append(stmt)
                        while self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                            pass
                except ParserError:
                    self._synchronize()
                if self.position == old_pos and not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                    self._advance()
            self._consume(TokenType.RBRACE, "Expected '}' after method body")

        location = name_token.location
        return FunctionDefinitionNode(name, parameters, return_type, body, location, impl_target=impl_target, generic_params=generic_params if generic_params else None, trait_bounds=trait_bounds if trait_bounds else None)

    def _parse_extern_fn(self) -> Optional[ASTNode]:
        """Parse extern function declaration: extern fn name(params) -> type"""
        # Expect 'fn' keyword after 'extern'
        if not self._match(TokenType.DEF) and not self._match(TokenType.FN):
            # Allow both 'def' and 'fn' as function keyword
            self._error("Expected 'fn' or 'def' after 'extern'")

        # Get function name
        name_token = self._consume_identifier_or_keyword("Expected function name")
        name = name_token.value
        generic_params, trait_bounds = self._consume_generic_params()
        if generic_params:
            name = name + generic_params
        if generic_params:
            name = name + generic_params
        if generic_params:
            name = name + generic_params

        # Parameters
        self._consume(TokenType.LPAREN, "Expected '(' after function name")
        parameters = []
        is_variadic = False

        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            # Check for variadic marker
            if self._match(TokenType.DOTDOTDOT):
                is_variadic = True
                break

            # Check for "..." as identifier (alternative syntax)
            if self._check(TokenType.IDENTIFIER) and self._peek().value == "...":
                self._advance()
                is_variadic = True
                break

            param_name = self._consume_identifier_or_keyword("Expected parameter name")
            param_type = None

            # Type annotation required for extern fn
            if self._match(TokenType.COLON):
                # NOO-3455: unified type-parser (fn-type-signature `fn(*void) -> *void`,
                # generics, T[]); `&T` (borrow) blijft een prefix. Fallback op het
                # legacy-pad als de unified parser niets levert.
                amp = ""
                while self._match(TokenType.AMPERSAND):
                    amp += "&"
                saved_pos = self.position
                unified = self._parse_type_annotation()
                if unified is not None:
                    param_type = amp + unified
                else:
                    self.position = saved_pos
                    # Handle pointer types like *char, *void, ^void, &int (borrow ref)
                    type_str = ""
                    while self._match(TokenType.MULTIPLY):
                        type_str += "*"
                    while self._match(TokenType.POWER):
                        type_str += "**"
                    while self._match(TokenType.CARET):
                        type_str += "^"
                    while self._match(TokenType.AMPERSAND):
                        type_str += "&"
                    type_token = self._consume_identifier_or_keyword("Expected type annotation")
                    type_str += type_token.value
                    param_type = type_str
            else:
                # Type might come without colon for extern fn (type-only params)
                # Check if next token looks like a type
                pass

            # Default value: param: type = expr
            default_val = None
            if self._match(TokenType.ASSIGN):
                default_val = self._parse_expression()
            parameters.append(ParameterNode(param_name.value, param_type, param_name.location, default_val))

            # Comma between parameters
            if not self._match(TokenType.COMMA):
                break

        self._consume(TokenType.RPAREN, "Expected ')' after parameters")

        # Return type (required for extern fn)
        return_type = None
        if self._match(TokenType.ARROW) or self._match(TokenType.COLON):
            # Handle pointer types (both * and ^ syntax)
            type_str = ""
            while self._match(TokenType.MULTIPLY):
                type_str += "*"
            while self._match(TokenType.POWER):
                type_str += "**"
            while self._match(TokenType.CARET):
                type_str += "^"
            # Handle array return type: [Type]
            if self._check(TokenType.LBRACKET):
                self._advance()  # consume [
                inner = ""
                if self._check(TokenType.IDENTIFIER):
                    inner = self._advance().value
                self._consume(TokenType.RBRACKET, "Expected ] in array type")
                type_str += f"[{inner}]"
            else:
                type_token=self._consume_identifier_or_keyword("Expected return type")
                type_str += type_token.value
            # Handle optional type: Type?
            if self._check(TokenType.OPTIONAL):
                self._advance()
                type_str += "?"
            return_type = type_str

        # Optional semicolon
        self._match(TokenType.SEMICOLON)

        location = name_token.location
        return ExternFnDeclarationNode(name, parameters, return_type, is_variadic, location)

    def _parse_extern_struct(self) -> Optional[ASTNode]:
        """Parse extern struct declaration: extern struct Name { field: Type, ... }"""
        # Consume 'struct' keyword
        self._advance()  # consume 'struct'
        
        # Get struct name
        name_token = self._consume(TokenType.IDENTIFIER, "Expected struct name")
        name = name_token.value
        
        # Parse fields
        fields = []
        if self._match(TokenType.LBRACE):
            # Skip INDENT/NEWLINE after {
            while self._check(TokenType.INDENT) or self._check(TokenType.NEWLINE):
                self._advance()
            
            while not self._check(TokenType.RBRACE) and not self._check(TokenType.EOF):
                # Skip INDENT/NEWLINE/DEDENT
                while self._check(TokenType.INDENT) or self._check(TokenType.NEWLINE) or self._check(TokenType.DEDENT):
                    self._advance()
                if self._check(TokenType.RBRACE) or self._check(TokenType.EOF):
                    break
                
                # Field: name: Type or fn method(self, params) -> RetType
                if self._check(TokenType.FN):
                    # Method declaration: fn name(self, params) -> RetType
                    self._advance()  # consume 'fn'
                    method_name_token = self._consume_identifier_or_keyword("Expected method name")
                    method_name = method_name_token.value
                    # Parse parameters
                    self._consume(TokenType.LPAREN, "Expected '(' after method name")
                    params = []
                    while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
                        param_name = self._consume_identifier_or_keyword("Expected parameter name")
                        param_type = None
                        if self._match(TokenType.COLON):
                            param_type = self._parse_type_str()
                        params.append((param_name.value, param_type))
                        if not self._match(TokenType.COMMA):
                            break
                    self._consume(TokenType.RPAREN, "Expected ')' after parameters")
                    ret_type = None
                    if self._match(TokenType.ARROW):
                        ret_type = self._parse_type_str()
                    fields.append(('fn', method_name, params, ret_type))
                else:
                    # Regular field: name: Type
                    field_name = self._consume_identifier_or_keyword("Expected field name")
                    field_type = None
                    if self._match(TokenType.COLON):
                        field_type = self._parse_type_str()
                    fields.append((field_name.value, field_type))
                
                # Skip NEWLINE/INDENT/DEDENT between fields
                while self._check(TokenType.NEWLINE) or self._check(TokenType.INDENT) or self._check(TokenType.DEDENT):
                    self._advance()
                # Optional comma
                self._match(TokenType.COMMA)
            
            # Skip DEDENT before }
            while self._check(TokenType.DEDENT) or self._check(TokenType.NEWLINE):
                self._advance()
            self._consume(TokenType.RBRACE, "Expected '}' after struct fields")
        
        # Optional semicolon
        self._match(TokenType.SEMICOLON)
        
        return ExternStructDeclarationNode(name, fields, name_token.location)

    def _parse_type_str(self) -> str:
        """Parse a type string like 'string', 'int', '*Type', 'List<Type>', etc."""
        type_str = ""
        # Handle pointer prefix
        while self._match(TokenType.MULTIPLY):
            type_str += "*"
        while self._match(TokenType.POWER):
            type_str += "**"
        while self._match(TokenType.CARET):
            type_str += "^"
        
        if self._check(TokenType.IDENTIFIER):
            type_str += self._advance().value
            # Handle generic types: List<Type>, Option<Type>, etc.
            if self._check(TokenType.LT):
                self._advance()  # consume '<'
                inner = self._parse_type_str()
                if self._check(TokenType.GT):
                    self._advance()  # consume '>'
                type_str += f"<{inner}>"
        elif self._check(TokenType.LBRACKET):
            # Array type: [Type] — en NOO-3455: [N]T / [N; T] (grootte declaratief)
            self._advance()
            if self._match(TokenType.NUMBER):
                self._match(TokenType.SEMICOLON)
            inner = self._parse_type_str()
            self._consume(TokenType.RBRACKET, "Expected ']'")
            type_str += f"[{inner}]"
        
        # NOO-3455: array-suffixes Type[] en Type[N] (vaste grootte — declaratief)
        while self._check(TokenType.LBRACKET) and type_str:
            self._advance()
            if self._match(TokenType.NUMBER):
                self._match(TokenType.SEMICOLON)
            if self._match(TokenType.RBRACKET):
                type_str += "[]"
            else:
                break
        # NOO-3455: suffix-pointer `T*` -> canoniek `*T` (zie _parse_type_annotation)
        if type_str and self._check(TokenType.MULTIPLY) and not type_str.endswith("]"):
            stars = 0
            while self._match(TokenType.MULTIPLY):
                stars += 1
            type_str = "*" * stars + type_str
        
        # Handle optional type: Type?
        if self._check(TokenType.OPTIONAL):
            self._advance()
            type_str += "?"
        
        return type_str if type_str else None

    def _parse_extern_call_delegate(self) -> Optional[ASTNode]:
        """Parse extern call delegate: extern \"function_name\""""
        string_token = self._consume(TokenType.STRING, "Expected string after 'extern'")
        callee = string_token.value
        
        # Optional semicolon
        self._match(TokenType.SEMICOLON)
        
        return ExternCallDelegateNode(callee, string_token.location)

    def _parse_expression(self) -> Optional[ASTNode]:
        """Parse expression (lowest precedence)"""
        return self._parse_assignment()

    def _parse_range(self) -> Optional[ASTNode]:
        """Parse range expression: start..end (e.g., 0..N for for-in loops)"""
        expr = self._parse_ternary()
        if self._check(TokenType.DOTDOT):
            self._advance()  # consume '..'
            right = self._parse_or()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '..' in range",
                    self._previous().location,
                )
                raise error
            location = expr.location if expr else self._previous().location
            return BinaryExpressionNode("..", expr, right, location)
        return expr

    def _parse_assignment(self) -> Optional[ASTNode]:
        """Parse assignment expression (including field assignment: obj.field = val)"""
        expr = self._parse_range()

        if self._match(TokenType.ASSIGN):
            assign_location = self._previous().location
            value = self._parse_assignment()
            if value is None:
                # TICKET-271: Raise error instead of silently ignoring incomplete assignment
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected value after '=' in assignment",
                    assign_location,
                    [
                        ErrorSuggestion(
                            message="Add a value after '=' (e.g., x = 42)",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            # Check if left side is a field access (obj.field)
            if isinstance(expr, FieldAccessNode):
                return FieldAssignmentNode(expr.object, expr.field_name, value, location)
            # Regular assignment
            return BinaryExpressionNode("=", expr, value, location)

        # Compound assignment: +=, -=, *=, /=, %=
        compound_ops = [
            (TokenType.PLUS, "+"),
            (TokenType.MINUS, "-"),
            (TokenType.MULTIPLY, "*"),
            (TokenType.DIVIDE, "/"),
            (TokenType.MODULO, "%"),
        ]
        for tok_type, op_str in compound_ops:
            if (self._check(tok_type) and
                self.position + 1 < len(self.tokens) and
                self.tokens[self.position + 1].type == TokenType.ASSIGN):
                self._advance()  # consume operator
                self._advance()  # consume =
                compound_loc = self._previous().location
                rhs = self._parse_assignment()
                if rhs is None:
                    error = self._create_parser_error(
                        ErrorCode.EXPECTED_EXPRESSION,
                        f"Expected value after '{op_str}='",
                        compound_loc,
                    )
                    raise error
                location = expr.location
                binary_expr = BinaryExpressionNode(op_str, expr, rhs, location)
                if isinstance(expr, FieldAccessNode):
                    return FieldAssignmentNode(expr.object, expr.field_name, binary_expr, location)
                return BinaryExpressionNode("=", expr, binary_expr, location)

        return expr

    def _parse_ternary(self) -> Optional[ASTNode]:
        """Parse ternary expression: condition ? true_expr : false_expr"""
        expr = self._parse_or()
        
        if self._check(TokenType.OPTIONAL):
            # Ternary: expr ? true_expr : false_expr
            self._advance()  # consume ?
            true_expr = self._parse_ternary()  # right-associative
            if true_expr is None:
                raise self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '?' in ternary",
                    self._previous().location,
                )
            if not self._match(TokenType.COLON):
                raise self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected ':' in ternary expression",
                    self._previous().location,
                )
            false_expr = self._parse_ternary()  # right-associative
            if false_expr is None:
                raise self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after ':' in ternary",
                    self._previous().location,
                )
            location = expr.location if expr else self._previous().location
            return TernaryExpressionNode(expr, true_expr, false_expr, location)
        
        return expr

    def _parse_or(self) -> Optional[ASTNode]:
        """Parse logical OR expression"""
        expr = self._parse_null_coalescing()

        while self._match(TokenType.OR):
            op_location = self._previous().location
            right = self._parse_null_coalescing()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after 'or' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after 'or'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("||", expr, right, location)

        return expr

    def _parse_null_coalescing(self) -> Optional[ASTNode]:
        """Parse null coalescing expression: a ?? b"""
        expr = self._parse_and()

        while self._match(TokenType.NULL_COALESCE):
            op_location = self._previous().location
            right = self._parse_and()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '??' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after '??'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("??", expr, right, location)

        return expr

    def _parse_and(self) -> Optional[ASTNode]:
        """Parse logical AND expression"""
        expr = self._parse_bitwise_or()

        while self._match(TokenType.AND):
            op_location = self._previous().location
            right = self._parse_bitwise_or()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after 'and' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after 'and'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("&&", expr, right, location)

        return expr

    def _parse_bitwise_or(self) -> Optional[ASTNode]:
        """Parse bitwise OR expression: a | b"""
        expr = self._parse_bitwise_xor()

        while self._match(TokenType.PIPE):
            op_location = self._previous().location
            right = self._parse_bitwise_xor()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '|' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after '|'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("|", expr, right, location)

        return expr

    def _parse_bitwise_xor(self) -> Optional[ASTNode]:
        """Parse bitwise XOR expression: a ^ b"""
        expr = self._parse_bitwise_and()

        while self._match(TokenType.CARET):
            op_location = self._previous().location
            right = self._parse_bitwise_and()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '^' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after '^'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("^", expr, right, location)

        return expr

    def _parse_bitwise_and(self) -> Optional[ASTNode]:
        """Parse bitwise AND expression: a & b

        Note: TokenType.AMPERSAND serves dual purpose — unary address-of (&x)
        and binary bitwise AND (a & b). The unary case is handled in _parse_unary
        (which is reached only when '&' is at the start of an expression). When we
        reach this method, expr is already parsed, so '&' here must be binary AND.
        """
        expr = self._parse_equality()

        while self._match(TokenType.AMPERSAND):
            op_location = self._previous().location
            right = self._parse_equality()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '&' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after '&'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode("&", expr, right, location)

        return expr

    def _parse_equality(self) -> Optional[ASTNode]:
        """Parse equality expression"""
        expr = self._parse_comparison()

        while self._match(TokenType.EQ, TokenType.NE):
            operator = "==" if self._previous().value == "==" else "!="
            op_location = self._previous().location
            right = self._parse_comparison()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        return expr

    def _parse_type_in_expression(self) -> Optional[str]:
        """Parse a type name in expression context (for generic arguments like <Token, string>).
        Simpler than _parse_type_annotation - just reads identifier + optional nested generics."""
        if not self._match(TokenType.IDENTIFIER):
            return None
        type_str = self._previous().value
        # Handle nested generics: Map<string, Array<Token>>
        if self._check(TokenType.LT):
            self._advance()
            type_str += "<"
            first = self._parse_type_in_expression()
            if first:
                type_str += first
            while self._match(TokenType.COMMA):
                type_str += ", "
                next_t = self._parse_type_in_expression()
                if next_t:
                    type_str += next_t
            if self._match(TokenType.GT):
                type_str += ">"
        return type_str

    def _parse_comparison(self) -> Optional[ASTNode]:
        """Parse comparison expression"""
        expr = self._parse_shift()

        while self._match(TokenType.LT, TokenType.GT, TokenType.LE, TokenType.GE):
            operator = self._previous().value
            op_location = self._previous().location
            right = self._parse_shift()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        # NOO-3455: Python-identiteit `a is b` / `a is not b` (operator.nc).
        # `is` lext als IDENTIFIER; in NC is identiteit van waarden gelijk aan
        # (on)gelijkheid -> `==` / `!=`. Guard: na `is` moet een operand volgen
        # (een variabele die toevallig `is` heet, zoals `is = 1` of `f(is)`,
        # blijft een gewone identifier).
        while self._check(TokenType.IDENTIFIER) and (self._peek() is not None) \
                and self._peek().value == 'is' and (self._peek_next() is not None) \
                and self._peek_next().type not in (
                    TokenType.ASSIGN, TokenType.RPAREN, TokenType.COMMA,
                    TokenType.SEMICOLON, TokenType.RBRACE, TokenType.RBRACKET,
                    TokenType.DOT, TokenType.ARROW, TokenType.COLON, TokenType.EOF,
                    TokenType.NEWLINE):
            op_location = self._peek().location
            self._advance()  # 'is'
            operator = "=="
            if self._check(TokenType.IDENTIFIER) and (self._peek() is not None) \
                    and self._peek().value == 'not':
                self._advance()
                operator = "!="
            right = self._parse_shift()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after 'is' operator",
                    op_location,
                    [ErrorSuggestion(message="Add an expression after 'is'", confidence=0.95)]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        # NOO-3455: membership `b in a` (operator.nc: `return b in a`).
        # Sequentie-lidmaatschap, neergezonken naar de runtime-call
        # __nc_in(a, b): NC-array -> element-scan, string -> substring-test
        # (zelfde header-herkenning als array_length). Zelfde prioriteit als
        # vergelijkingen; lager dan shift. `for x in y` komt hier nooit (de
        # for-parser consumeert zijn `in` zelf, vóór de expressie).
        while self._check(TokenType.IN):
            op_location = self._peek().location if self._peek() else None
            self._advance()
            right = self._parse_shift()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after 'in' operator",
                    op_location,
                    [ErrorSuggestion(message="Add a sequence after 'in'", confidence=0.95)]
                )
                raise error
            location = expr.location if expr.location is not None else op_location
            expr = FunctionCallNode(IdentifierNode("__nc_in", location), [expr, right], location)

        return expr

    def _parse_shift(self) -> Optional[ASTNode]:
        """Parse shift expression: a << b, a >> b"""
        expr = self._parse_term()

        while self._match(TokenType.LSHIFT, TokenType.RSHIFT):
            operator = self._previous().value
            op_location = self._previous().location
            right = self._parse_term()
            if right is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        return expr

    def _parse_term(self) -> Optional[ASTNode]:
        """Parse term expression (addition/subtraction)"""
        expr = self._parse_factor()

        while (self._check(TokenType.PLUS) or self._check(TokenType.MINUS)) and not (self.position + 1 < len(self.tokens) and self.tokens[self.position + 1].type == TokenType.ASSIGN):
            self._match(TokenType.PLUS, TokenType.MINUS)
            operator = self._previous().value
            op_location = self._previous().location
            right = self._parse_factor()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        return expr

    def _parse_factor(self) -> Optional[ASTNode]:
        """Parse factor expression (multiplication/division)"""
        expr = self._parse_power()

        while self._check(TokenType.MULTIPLY) or self._check(TokenType.DIVIDE) or self._check(TokenType.MODULO):
            # POINTER DEREF FIX: NC has no NEWLINE tokens. Check if '*' is actually
            # the start of a dereference assignment on a new line (*p = value).
            # Pattern: MULTIPLY IDENTIFIER ASSIGN → this is *p = val, not a * p
            if self._check(TokenType.MULTIPLY):
                next_pos = self.position + 1
                next_next = self.position + 2
                if (next_next < len(self.tokens) and 
                    self.tokens[next_pos].type == TokenType.IDENTIFIER and
                    self.tokens[next_next].type == TokenType.ASSIGN):
                    break  # Stop — this * belongs to the next statement
                # internal-ref: *(expr) = value vorm. Balanced-paren lookahead:
                # scan voorbij het matchende ')' van de deref-operand en check
                # of daar ASSIGN staat. Zonder deze tak fused de vorige
                # expressie met de deref-store als vermenigvuldiging
                # (fill(..) * (buf+0) = 13 → multiply-codegen, stil).
                if (next_pos < len(self.tokens) and 
                        self.tokens[next_pos].type == TokenType.LPAREN):
                    depth = 0
                    scan = next_pos
                    while scan < len(self.tokens):
                        tt = self.tokens[scan].type
                        if tt == TokenType.LPAREN:
                            depth += 1
                        elif tt == TokenType.RPAREN:
                            depth -= 1
                            if depth == 0:
                                break
                        scan += 1
                    if (scan + 1 < len(self.tokens) and 
                            self.tokens[scan + 1].type == TokenType.ASSIGN):
                        break  # * ( … ) = → deref-store van het VOLGENDE statement
            # Also skip compound assignment (*p += val etc.)
            if self.position + 1 < len(self.tokens) and self.tokens[self.position + 1].type == TokenType.ASSIGN:
                break
            self._match(TokenType.MULTIPLY, TokenType.DIVIDE, TokenType.MODULO)
            operator = self._previous().value
            op_location = self._previous().location
            right = self._parse_unary()
            if right is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            location = expr.location
            expr = BinaryExpressionNode(operator, expr, right, location)

        return expr

    def _parse_power(self) -> Optional[ASTNode]:
        """internal-ref: Parse power expression: base ** exponent (right-assoc, binds
        tighter than * / %). `2 ** 3 ** 2` = 2 ** (3 ** 2) = 512.

        Voorheen had de lexer geen POWER-token: `x ** 0.5` lexete als
        `x * (*0.5)` (tweede * = deref) en degradeerde stil tot
        vermenigvuldiging — sqrt(x) gaf 0 en 2.0**10.0 gaf 20.
        """
        expr = self._parse_unary()

        if self._check(TokenType.POWER):
            op_location = self._peek().location
            self._advance()  # consume '**'
            # Rechts-associatief: 2 ** 3 ** 2 → 2 ** (3 ** 2)
            right = self._parse_power()
            if right is None:
                raise self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '**' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add an expression after '**' (e.g., 2 ** 10)",
                            confidence=0.95
                        )
                    ]
                )
            location = expr.location if expr else op_location
            return BinaryExpressionNode("**", expr, right, location)

        return expr

    def _parse_unary(self) -> Optional[ASTNode]:
        """Parse unary expression (including & and * for pointers)"""
        # Address-of operator: &expr
        if self._match(TokenType.AMPERSAND):
            op_location = self._previous().location
            operand = self._parse_unary()
            if operand is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '&' (address-of) operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add a variable or expression after '&'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            return UnaryExpressionNode('&', operand, op_location)
        
        # Dereference operator: *expr (only when * is at start of expression)
        if self._match(TokenType.MULTIPLY):
            op_location = self._previous().location
            operand = self._parse_unary()
            if operand is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '*' (dereference) operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add a pointer expression after '*'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            return UnaryExpressionNode('*', operand, op_location)

        # internal-ref: '**' in prefix-positie = dubbele deref (NOOIT macht).
        # Het POWER-token is binair; als het hier (unair/prefix) opduikt was
        # de bedoeling altijd **ptr-deref — vóór het POWER-token lexete de
        # lexer dit als twee MULTIPLY-derefs. Macht is postfix-binair
        # (base ** exp), dus prefix-POWER kan geen geldige macht zijn.
        if self._match(TokenType.POWER):
            op_location = self._previous().location
            operand = self._parse_unary()
            if operand is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after '**' (double dereference) operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message="Add a pointer expression after '**' (e.g., **pp)",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            # Dubbele deref = deref van deref
            inner = UnaryExpressionNode('*', operand, op_location)
            return UnaryExpressionNode('*', inner, op_location)
        
        # Standard unary operators: !expr, -expr, ~expr (bitwise NOT), +expr (unary plus/no-op)
        if self._match(TokenType.NOT, TokenType.MINUS, TokenType.TILDE, TokenType.PLUS):
            operator = self._previous().value
            op_location = self._previous().location
            operand = self._parse_unary()
            if operand is None:
                # SILENT FAILURE FIX: Raise error for missing operand
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    f"Expected expression after '{operator}' operator",
                    op_location,
                    [
                        ErrorSuggestion(
                            message=f"Add an expression after '{operator}'",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            return UnaryExpressionNode(operator, operand, op_location)

        return self._parse_cast()
    
    def _parse_cast(self) -> Optional[ASTNode]:
        """Parse cast expression: expr as Type
        
        Cast has precedence between unary and call:
        - *ptr as *i32 means (*ptr) as *i32 (dereference first, then cast)
        - func() as i32 means (func()) as i32 (call first, then cast)
        
        Supported type syntax:
        - i32, i64, f32, f64, bool
        - *i32, *i64 (pointer types)
        - *Type (pointer to struct type)
        """
        expr = self._parse_call()
        
        # POINTER DEREF: ptr @ idx — load value at pointer + offset.
        # This is NC's pointer indexing operator (like LLVM GEP + load).
        while self._check(TokenType.MATMUL):
            self._advance()  # consume '@'
            at_location = self._previous().location
            index = self._parse_call()
            if index is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected index expression after '@' operator",
                    at_location,
                    [
                        ErrorSuggestion(
                            message="Add an index after '@' (e.g., ptr @ 0)",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            if expr:
                location = expr.location
                expr = BinaryExpressionNode("@", expr, index, location)
        
        # Check for 'as' keyword
        while self._match(TokenType.AS):
            location = self._previous().location
            
            # Parse target type - handle pointer types (*Type)
            # NOO-3455: in een `as`-cast is een trailing `*` vermenigvuldiging
            # (`x as float64 * LIM`), geen suffix-pointer.
            target_type = self._parse_type_annotation(allow_suffix_ptr=False)
            
            # FIX: Raise error if no type follows 'as' keyword
            if target_type is None or target_type == "":
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_TYPE,
                    "Expected type after 'as' in cast expression",
                    location,
                    [
                        ErrorSuggestion(
                            message="Add a type after 'as' (e.g., x as i32, ptr as *i64)",
                            confidence=0.95
                        )
                    ]
                )
                raise error
            
            if expr:
                expr = CastExpressionNode(expr, target_type, location)
        
        return expr
    
    def _relptr_enabled(self) -> bool:
        """internal-ref (F4): NC_RELPTR-vlag alleen hier checken - bij UIT is de
        `rel`-surface volledig afwezig (byte-identieke legacy-parser)."""
        import os as _os
        return _os.environ.get("NC_RELPTR", "0") == "1"

    def _try_parse_rel_type(self) -> bool:
        """internal-ref (F4, NC_RELPTR): parseer `rel T<N>` - N  {1,2,4,8}.

        Consumeert `rel`, het target-type en de optionele `<'breedte'>`;
        anders backoff naar legacy (False, niets gegeten). De aanroeper geeft
        "rel" terug als type-annotatie; de semantiek (offset-veld) leeft in
        nc_to_nir/nc_to_c, alleen bij NC_RELPTR=1.
        """
        if not (self._check(TokenType.IDENTIFIER) and self._peek().value == "rel"):
            return False
        saved = self.position
        self._advance()  # consume 'rel'
        # Target-type: identifier of bekende type-keyword (i64 zit niet in
        # type_keywords maar is IDENTIFIER; 'int' kan DEF/RETURN zijn - accepteer
        # beide vormen zoals de klassieke reader dat doet).
        if not (self._check(TokenType.IDENTIFIER) or self._check(TokenType.TYPE)
                or self._check(TokenType.RETURN) or self._check(TokenType.DEF)
                or self._check(TokenType.FN) or self._check(TokenType.MATCH)
                or self._check(TokenType.FOR) or self._check(TokenType.IN)):
            self.position = saved
            return False
        self._advance()  # consume target-type
        # Optionele breedte: <1> <2> <4> <8>
        if self._check(TokenType.LT):
            self._advance()
            if not self._check(TokenType.NUMBER):
                self.position = saved
                return False
            width = str(self._advance().value)
            if width not in ("1", "2", "4", "8"):
                self.position = saved
                return False
            if not self._match(TokenType.GT):
                self.position = saved
                return False
        return True

    def _parse_rel_field_width(self) -> Optional[str]:
        """internal-ref (F4, NC_RELPTR): veld-context-finisher na een `rel`-token.

        Veldvorm: `left: rel Node` of `left: rel Node<4>` of kaal
        `left: rel<4>` / `left: rel`. Consumeert het target-type-token
        (nodig - anders wordt het een phantom-veld) en de optionele
        `<N>`-breedte. Geeft "rel" terug als annotatie; None + terugrol
        bij een patroon dat niet lijkt op een rel-veld.
        """
        saved = self.position
        # Optioneel target-type (identifier of type-keyword)
        if self._check(TokenType.IDENTIFIER) or self._check(TokenType.TYPE) \
                or self._check(TokenType.RETURN) or self._check(TokenType.DEF) \
                or self._check(TokenType.FN) or self._check(TokenType.MATCH) \
                or self._check(TokenType.FOR) or self._check(TokenType.IN):
            self._advance()
        # Optionele breedte <N>
        if self._check(TokenType.LT):
            self._advance()
            if not self._check(TokenType.NUMBER):
                self.position = saved
                return None
            width = str(self._advance().value)
            if width not in ("1", "2", "4", "8"):
                self.position = saved
                return None
            if not self._match(TokenType.GT):
                self.position = saved
                return None
        return "rel"

    def _try_parse_fn_type_signature(self) -> Optional[str]:
        """internal-ref: parse fn-type-signature `fn(T1, T2) -> Ret` na een geconsumeerd
        'fn'-type-token. Geeft canonieke string terug ('fn(int64) -> void') of None
        als er geen directe LPAREN volgt (dan is het gewoon een type met naam fn).
        De inline-lambda (expressie-context) gebruikt deze functie niet."""
        if not self._check(TokenType.LPAREN):
            return None
        self._advance()  # consume '('
        fn_params = []
        while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
            pt = self._parse_type_annotation()
            fn_params.append(pt if pt else "i64")
            if not self._match(TokenType.COMMA):
                break
        self._consume(TokenType.RPAREN, "Expected ')' after fn-type parameters")
        sig = "fn(" + ", ".join(fn_params) + ")"
        # NOO-3455: `fn(*void): *void` (cache.nc) = zelfde signatuur als
        # `fn(*void) -> *void`; de ':' is een alternatieve return-scheider.
        if self._match(TokenType.COLON):
            rt = self._parse_type_annotation()
            sig += " -> " + (rt if rt else "void")
        elif self._match(TokenType.ARROW):
            rt = self._parse_type_annotation()
            sig += " -> " + (rt if rt else "void")
        return sig

    def _split_rshift_in_type(self) -> None:
        """NOO-3455: `List<Dict<string, int>>` lext `>>` als RSHIFT. In
        type-positie zijn het twee sluitende `>`: splits de token in-place in
        GT + GT (alleen aangeroepen vanaf type-parsers, nooit in expressies)."""
        if self._check(TokenType.RSHIFT):
            tok = self._peek() or self.tokens[self.position]
            self.tokens[self.position] = Token(TokenType.GT, ">", tok.location)
            self.tokens.insert(self.position + 1, Token(TokenType.GT, ">", tok.location))

    def _collect_nested_generic(self) -> str:
        """Verzamel generieke argumenten na een geconsumeerde `<` tot de
        bijpassende `>` (diepte-bewust). Vorm: `string,TypeInfo>` (zelfde
        stringvorm als de oude handmatige loop in de struct-veldparser)."""
        parts: list = []
        depth = 1
        while not self._check(TokenType.EOF):
            self._split_rshift_in_type()
            t = self._advance()
            if t.type == TokenType.LT:
                depth += 1
            elif t.type == TokenType.GT:
                depth -= 1
                if depth == 0:
                    parts.append(">")
                    break
            parts.append(str(t.value))
        return "".join(parts)

    def _parse_type_annotation(self, allow_suffix_ptr: bool = True) -> Optional[str]:
        """Parse type annotation including pointer types
        
        Supports:
        - Simple types: i32, i64, f32, f64, bool, string
        - Pointer types: *i32, ^i64, *MyStruct (both * and ^ syntax)
        - Generic types: List<i32>, Map<string, int>
        """
        type_str = ""
        
        # Handle pointer prefix: *Type or ^Type
        while self._match(TokenType.MULTIPLY):
            type_str += "*"
        while self._match(TokenType.POWER):
            type_str += "**"
        while self._match(TokenType.CARET):
            type_str += "^"
        
        # Get base type name (accept identifiers AND keywords like 'function'->DEF)
        # internal-ref (F4, NC_RELPTR): `rel T<2>`-surface. Bij vlag AAN eet de
        # rel-parser de tokens en geeft "rel" terug (semantiek in nc_to_nir);
        # bij vlag UIT vallen we door naar het klassieke pad (identiek gedrag).
        if self._relptr_enabled() and self._check(TokenType.IDENTIFIER) \
                and self._peek().value == "rel" and self._peek_next() is not None \
                and self._peek_next().type == TokenType.IDENTIFIER:
            if self._try_parse_rel_type():
                return "rel"
        type_keywords = {
            TokenType.DEF, TokenType.FN, TokenType.RETURN, TokenType.LET,
            TokenType.CONST, TokenType.IF, TokenType.ELIF, TokenType.ELSE,
            TokenType.FOR, TokenType.IN, TokenType.WHILE, TokenType.BREAK,
            TokenType.CONTINUE, TokenType.IMPORT, TokenType.FROM, TokenType.AS,
            TokenType.MATCH, TokenType.CASE, TokenType.DEFAULT,
            TokenType.ASYNC, TokenType.AWAIT, TokenType.YIELD,
            TokenType.TRUE, TokenType.FALSE, TokenType.NONE,
            TokenType.EXTERN, TokenType.LOOP, TokenType.TYPE,
            TokenType.FOREIGN, TokenType.STRUCT, TokenType.CLASS,
            TokenType.ENUM, TokenType.INTERFACE,
        }
        if self._match(TokenType.IDENTIFIER) or any(self._match(t) for t in type_keywords if self._check(t)):
            type_str += self._previous().value
            
            # internal-ref: fn-type-signature `fn(T1, T2) -> Ret` (callback-velden en
            # -parameters, bv. async_runtime.nc).
            if type_str == "fn":
                sig = self._try_parse_fn_type_signature()
                if sig is not None:
                    return sig
            
            # Handle generic parameters: Type<Arg1, Arg2>
            if self._match(TokenType.LT):
                type_str += "<"
                first = True
                while not self._check(TokenType.EOF):
                    self._split_rshift_in_type()
                    if self._check(TokenType.GT):
                        break
                    if not first:
                        if self._match(TokenType.COMMA):
                            type_str += ", "
                    first = False
                    
                    # Recursively parse type (for nested generics/pointers)
                    inner_type = self._parse_type_annotation()
                    if inner_type:
                        type_str += inner_type
                    else:
                        break
                
                if self._match(TokenType.GT):
                    type_str += ">"
            
            # Fase E: Handle array suffix: Type[] (e.g., f64[], i32[], i64[])
            # Zero or more [] suffixes: f64[][] = array of arrays
            # NOO-3455: vaste-grootte suffix Type[N] (bv. int64[4], int8[32]) —
            # genormaliseerd naar Type[] (NIR: PointerType elem); de grootte is
            # voor de compile-suite declaratief.
            while self._match(TokenType.LBRACKET):
                if self._match(TokenType.RBRACKET):
                    type_str += "[]"
                elif self._check(TokenType.NUMBER) and self._peek_second_is_rbracket():
                    self._advance()  # size
                    if self._match(TokenType.RBRACKET):
                        type_str += "[]"
                    else:
                        break
                elif self._check(TokenType.IDENTIFIER) or self._check(TokenType.FN):
                    # NOO-3455: Rust-vorm `List[float]` / `List[List[float]]` =
                    # generiek met één argument, genormaliseerd naar `List<float>`
                    # (zelfde stringvorm als `List<float>`; anders bleef de `]`
                    # staan -> Unexpected RBRACKET).
                    inner = self._parse_type_annotation(allow_suffix_ptr=False)
                    if inner and self._match(TokenType.RBRACKET):
                        type_str += "<" + inner + ">"
                    else:
                        break
                else:
                    # Not an array suffix — could be something else
                    break
            # NOO-3455: suffix-pointer `TreeNode*` / `TreeNode**` (tree.nc):
            # genormaliseerd naar het canonieke prefix-formulier `*TreeNode`
            # (nc_to_nir leest alléén startswith('*')). Alleen als het geen
            # array-suffix is (Type[]* blijft ongemoeid).
            if allow_suffix_ptr and type_str and not type_str.endswith("]"):
                stars = 0
                while self._check(TokenType.MULTIPLY):
                    self._advance()
                    stars += 1
                if stars:
                    type_str = "*" * stars + type_str
            # NOO-3455: optional-suffix `Type?` (gzip: `dest: string?`); niet op
            # cast-sites (allow_suffix_ptr=False: `x as int ? a : b` is ternary).
            if allow_suffix_ptr and self._check(TokenType.OPTIONAL):
                self._advance()
                type_str += "?"
            
            return type_str
        
        # Handle array type: [Type] or [Type; Size] (fixed-size array)
        if self._match(TokenType.LBRACKET):
            # NOO-3455: Go-vorm `[]T` (sys.nc: `-> []string`): lege haakjes, daarna
            # de element-type -> `T[]` (zelfde stringvorm als het Type[]-suffix).
            if self._check(TokenType.RBRACKET):
                self._advance()
                inner_go = self._parse_type_annotation()
                if inner_go:
                    return inner_go + "[]"
            # NOO-3455: prefix-form met grootte eerst: [16]*T — grootte overslaan,
            # normaliseer naar [*T] (zelfde NIR-afbeelding als Type[]).
            if self._match(TokenType.NUMBER):
                # [N]T of [N; T] — grootte is declaratief
                self._match(TokenType.SEMICOLON)
            inner = self._parse_type_annotation() or ""
            # Support fixed-size arrays: [i32; 5], [i32; 10], etc.
            if self._check(TokenType.SEMICOLON):
                self._advance()  # consume ';'
                if self._check(TokenType.NUMBER):
                    size = self._advance().value
                    inner = f"{inner}; {size}"
            if self._check(TokenType.RBRACKET):
                self._advance()
            return f"[{inner}]"

        # NOO-3455: optional-suffix `Type?` op elk basisvorm (gzip: `dest: string?`,
        # multiprocessing: `options.env ?`-vrije typen) — zelfde stringvorm als
        # bij return-types (`Type?`).
        if type_str and self._check(TokenType.OPTIONAL):
            self._advance()
            type_str += "?"
        # If we had * but no type name, it's an error
        if type_str and not type_str.endswith("*"):
            return None
        
        return type_str if type_str else None

    def _parse_call(self) -> Optional[ASTNode]:
        """Parse function call, array indexing, and field access"""
        expr = self._parse_primary()

        # Handle generic type arguments on identifiers: map_create<Type1, Type2>()
        # Disambiguate from comparison: if expr is IdentifierNode and next is < followed by
        # an uppercase identifier (type name), treat as generic. Otherwise leave for _parse_comparison.
        if isinstance(expr, IdentifierNode) and self._check(TokenType.LT):
            saved_pos = self.position
            self._advance()  # consume <
            if self._check(TokenType.IDENTIFIER):
                next_val = self._peek().value
                # Type names start with uppercase (Token, ASTNode, etc.) or are known lowercase types
                is_type = False
                if next_val and len(next_val) > 0:
                    first_char = next_val[0]
                    if first_char.isupper():
                        is_type = True
                    elif next_val in ('string', 'int', 'bool', 'float', 'double', 'byte'):
                        is_type = True
                
                # BUGFIX: Disambiguate generic <T> from comparison (i < N).
                # Only treat as generic if a matching '>' exists before a
                # closing token. Without this, `while (i < N)` silently fails
                # because N (uppercase) looks like a type name after '<'.
                if is_type:
                    has_close_gt = False
                    for _i in range(self.position + 1, min(self.position + 20, len(self.tokens))):
                        _tok = self.tokens[_i]
                        if _tok.type == TokenType.GT:
                            has_close_gt = True
                            break
                        # NOO-3455 (4dec): '||'/'&&' kunnen nooit IN generic-type-args
                        # staan — bij `if (a < B || a > C)` is de '>' van de tweede
                        # vergelijking een vals sluit-teken; behandeld als vergelijking.
                        if _tok.type in (TokenType.RPAREN, TokenType.LBRACE,
                                         TokenType.SEMICOLON, TokenType.NEWLINE,
                                         TokenType.DEDENT, TokenType.OR,
                                         TokenType.AND):
                            break
                    if not has_close_gt:
                        is_type = False  # It's a comparison, not a generic
                
                if is_type:
                    # This is a generic! Parse type arguments: <Type1, Type2>
                    type_args = []
                    first_type = self._parse_type_in_expression()
                    if first_type:
                        type_args.append(first_type)
                    while self._match(TokenType.COMMA):
                        next_type = self._parse_type_in_expression()
                        if next_type:
                            type_args.append(next_type)
                    self._consume(TokenType.GT, "Expected '>' after generic type arguments")
                    # Store type_args on the identifier node for later use
                    expr.type_arguments = type_args
                else:
                    # Not a type name - backtrack
                    self.position = saved_pos
            else:
                # Not an identifier after < - backtrack
                self.position = saved_pos

        while True:
            # Array indexing: arr[index]
            if self._match(TokenType.LBRACKET):
                # NOO-3455 (spiegel-stdlib): open-start slice arr[:end] /
                # arr[:end:step-loos] — Python-ported modules (head, take,
                # drop, freq, parallel, partition, sort, splitat). De
                # bestaande slice-path hieronder dekt al arr[start:] en
                # arr[start:end]; dit is het start-loze variant-pad.
                if self._check(TokenType.COLON):
                    self._advance()  # consume leading ':'
                    end_expr = None
                    if not self._check(TokenType.RBRACKET):
                        end_expr = self._parse_expression()
                    self._consume(TokenType.RBRACKET, "Expected ] after slice")
                    location = expr.location
                    slice_args = [expr, NumberLiteralNode(0, location)]
                    if end_expr:
                        slice_args.append(end_expr)
                    else:
                        len_call = FunctionCallNode(IdentifierNode("len", location), [expr], location)
                        slice_args.append(len_call)
                    expr = FunctionCallNode(IdentifierNode("__slice", location), slice_args, location)
                    continue
                index = self._parse_expression()
                if index is None:
                    location = self._peek().location if self._peek() else self._previous().location
                    error = self._create_parser_error(
                        ErrorCode.EXPECTED_EXPRESSION,
                        "Expected expression after '[' in array indexing",
                        location,
                        [
                            ErrorSuggestion(
                                message="Add an index expression like arr[0] or arr[i]",
                                confidence=0.9
                            )
                        ]
                    )
                    raise error
                # Handle slice: arr[start:] or arr[start:end]
                if self._check(TokenType.COLON):
                    self._advance()  # consume :
                    end_expr = None
                    if not self._check(TokenType.RBRACKET):
                        end_expr = self._parse_expression()
                    self._consume(TokenType.RBRACKET, "Expected ] after slice")
                    location = expr.location
                    slice_args = [expr, index]
                    if end_expr:
                        slice_args.append(end_expr)
                    else:
                        # Open-ended slice: arr[start:] -> __slice(arr, start, len(arr))
                        # This ensures the LLVM IR call always has 3 args (avoids crash)
                        len_call = FunctionCallNode(IdentifierNode("len", location), [expr], location)
                        slice_args.append(len_call)
                    expr = FunctionCallNode(IdentifierNode("__slice", location), slice_args, location)
                else:
                    self._consume(TokenType.RBRACKET, "Expected ']' after array index")
                    location = expr.location
                    expr = ArrayIndexNode(expr, index, location)

            # Function call
            elif self._match(TokenType.LPAREN):
                arguments = []
                while not self._check(TokenType.RPAREN) and not self._check(TokenType.EOF):
                    # NOO-3455: keyword-argument `naam: expr` (pprint:
                    # `pformat(value, compact: true)`). Alleen aan het begin
                    # van een argument; `a ? b : c` en slices hebben de ':'
                    # nooit direct na de eerste identifier.
                    if self._check(TokenType.IDENTIFIER) and self._peek_next() is not None \
                            and self._peek_next().type == TokenType.COLON:
                        kw_tok = self._advance()
                        self._advance()  # ':'
                        kw_val = self._parse_expression()
                        if kw_val is not None:
                            arguments.append(KeywordArgNode(kw_tok.value, kw_val, kw_tok.location))
                    else:
                        # NOO-3455: splat-argument `f(*args)` / `f(**kw)` (Python-port,
                        # operator.nc): de `*` direct gevolgd door een naam is een
                        # unpack-markering, geen vermenigvuldiging -> marker overslaan,
                        # de naam zelf wordt het (positionele) argument.
                        if self._check(TokenType.MULTIPLY) and self._peek_next() is not None \
                                and self._peek_next().type == TokenType.IDENTIFIER:
                            while self._check(TokenType.MULTIPLY):
                                self._advance()
                        arg = self._parse_expression()
                        if arg is not None:
                            arguments.append(arg)

                    if not self._match(TokenType.COMMA):
                        break

                self._consume(TokenType.RPAREN, "Expected ')' after arguments")
                location = expr.location
                expr = FunctionCallNode(expr, arguments, location)

            # Field access: obj.field
            elif self._match(TokenType.DOT):
                # Accept identifiers AND keywords as field names (e.g., self.type, obj.match)
                _keyword_types = {TokenType.TYPE, TokenType.RETURN, TokenType.FN, TokenType.LET,
                    TokenType.IF, TokenType.ELSE, TokenType.WHILE, TokenType.FOR,
                    TokenType.STRUCT, TokenType.MATCH, TokenType.ENUM, TokenType.IMPORT,
                    TokenType.TRUE, TokenType.FALSE, TokenType.MODEL}
                if self._check(TokenType.IDENTIFIER):
                    field_token = self._advance()
                elif any(self._check(kt) for kt in _keyword_types):
                    field_token = self._advance()
                else:
                    field_token=self._consume_identifier_or_keyword("Expected field name after '.'")
                location = expr.location
                expr = FieldAccessNode(expr, field_token.value, location)

            # Static/enum access: Type::member
            elif self._match(TokenType.DOUBLE_COLON):
                member_token = self._consume_identifier_or_keyword("Expected member name after ::")
                location = expr.location
                expr = FieldAccessNode(expr, member_token.value, location)

            else:
                break

        return expr

    def _parse_primary(self) -> Optional[ASTNode]:
        """Parse primary expression"""
        # internal-ref: await expr (prefix, bindt als unary)
        if self._match(TokenType.AWAIT):
            location = self._previous().location
            operand = self._parse_unary()
            if operand is None:
                error = self._create_parser_error(
                    ErrorCode.EXPECTED_EXPRESSION,
                    "Expected expression after 'await'",
                    location,
                    [ErrorSuggestion(message="Add an expression after 'await'", confidence=0.95)]
                )
                raise error
            # internal-ref: desugar direct bij parse — de AST bevat de
            # async_runtime-call (async_future_await(operand, async_task_self())),
            # geen AwaitExpressionNode meer.
            return desugar_await_to_runtime_call(AwaitExpressionNode(operand, location))

        # NOO-3455: if-expressie in expressie-positie:
        #   let hit_rate: float = if total > 0 { a / b } else { 0.0 }
        #   entry.expires_at = if ttl > 0 { now + ttl } else { if c > 0 { x } else { 0 } }
        # (cache.nc, format.nc). Tak zijn verplicht `{ expr }`; `else if` is een
        # genest if-expressie. Desugar naar TernaryExpressionNode (NIR select),
        # dezelfde route als `cond ? a : b`. Alleen hier in _parse_primary: op
        # statement-positie blijft `if` het IfStatementNode-pad.
        if self._check(TokenType.IF):
            return self._parse_if_expression()

        # AI inference: infer(model, input)
        if self._match(TokenType.INFER):
            location = self._previous().location
            self._consume(TokenType.LPAREN, "Expected '(' after 'infer'")
            model = self._parse_expression()
            self._consume(TokenType.COMMA, "Expected ',' after model in infer()")
            input_data = self._parse_expression()
            self._consume(TokenType.RPAREN, "Expected ')' after infer arguments")
            return InferExpressionNode(model, input_data, location)

        # AI training: train(model, data, epochs=10, learning_rate=0.001)
        if self._match(TokenType.TRAIN):
            location = self._previous().location
            self._consume(TokenType.LPAREN, "Expected '(' after 'train'")
            model = self._parse_expression()
            self._consume(TokenType.COMMA, "Expected ',' after model in train()")
            data = self._parse_expression()

            # Optional named parameters
            epochs = None
            learning_rate = None
            while self._match(TokenType.COMMA):
                if self._check(TokenType.IDENTIFIER):
                    param_name = self._peek().value
                    if param_name == "epochs":
                        self._advance()  # consume identifier
                        self._consume(TokenType.ASSIGN, "Expected '=' after 'epochs'")
                        epochs = self._parse_expression()
                    elif param_name == "learning_rate":
                        self._advance()  # consume identifier
                        self._consume(TokenType.ASSIGN, "Expected '=' after 'learning_rate'")
                        learning_rate = self._parse_expression()
                    else:
                        break
                else:
                    break

            self._consume(TokenType.RPAREN, "Expected ')' after train arguments")
            return TrainExpressionNode(model, data, epochs, learning_rate, location)

        # Inline lambda/closure: fn(params) { body } or fn(params) -> Type { body}
        # internal-ref-disambiguatie: `fn(...)` is alleen een inline-lambda als na
        # de matchende `)` een `{` (body) of `->` (return type) volgt. Anders is
        # `fn` een identifier die aangeroepen wordt (bijv. `result = fn(result,
        # arr[i])` in accumulate.nc). Zonder deze check parste de parser dat als
        # lambda, crashte halverwege en leverde parse_source_new(strict=False)
        # een gerecoverde AST met stilletjes ontbrekende statements (de
        # internal-ref-klasse: 104 stdlib-modules rood op de 2dec-campagne).
        # NOO-3455: `func(params) -> T { ... }` = lambda met 'func'-keyword
        # (box.nc, constant.nc: `update(b, func(x: int) -> int { return x * 2 })`).
        # Zelfde disambiguatie als `fn(`: alleen lambda als na de matchende )
        # een { of -> volgt.
        if self._check(TokenType.IDENTIFIER) and self._peek().value == "func" \
                and self.position + 1 < len(self.tokens) \
                and self.tokens[self.position + 1].type == TokenType.LPAREN \
                and self._fn_paren_is_lambda():
            return self._parse_inline_lambda()

        if self._check(TokenType.FN) and self.position + 1 < len(self.tokens) and self.tokens[self.position + 1].type == TokenType.LPAREN:
            if self._fn_paren_is_lambda():
                return self._parse_inline_lambda()
            # internal-ref: `fn(...)` zonder lambda-body = call van een
            # functie-variabele genaamd `fn`. Consumeer `fn` als identifier;
            # het postfix-callpad hierboven wikkelt de `(...)` als call.
            self._advance()
            return IdentifierNode(self._previous().value, self._previous().location)
        # NOO-3455: `fn` als gewone naam zónder `(` erachter (workerpool/
        # parallel: `submit(pool, fn, [item])`, `map(fn, items, max_workers)`,
        # struct-literal `fn: fn`). Een lambda is altijd `fn(`, dus FN gevolgd
        # door iets anders dan LPAREN is een identifier.
        if self._check(TokenType.FN) and (self.position + 1 >= len(self.tokens)
                                          or self.tokens[self.position + 1].type != TokenType.LPAREN):
            self._advance()
            return IdentifierNode(self._previous().value, self._previous().location)

        _expr_identifier_types = {TokenType.IDENTIFIER, TokenType.MATMUL, TokenType.TENSOR,
                                    TokenType.MODEL, TokenType.INFER, TokenType.TRAIN,
                                    TokenType.DEFAULT,
                                    # NOO-3455: keywords als waarde/call-naam
                                    # (match-var in log/llvm_generator, type(x)-call in gzip,
                                    #  not(pred)-call in func, case.var in match.nc,
                                    #  from-waarde in email.nc)
                                    TokenType.MATCH, TokenType.TYPE, TokenType.NOT,
                                    TokenType.CASE, TokenType.FROM}
        # NOO-3455 (spiegel-stdlib): `def` als waarde (`if def == null`,
        # `return def` — args/isempty/isnil). Alleen als het NIET de
        # fn-declaratievorm `def name(...)` is; anders blijft het DEF-pad
        # (fn-definitie) staan.
        if self._check(TokenType.DEF) and self.position + 1 < len(self.tokens) \
                and self.tokens[self.position + 1].type != TokenType.IDENTIFIER:
            self._advance()
            return IdentifierNode(self._previous().value, self._previous().location)
        if any(self._check(t) for t in _expr_identifier_types) and self._match(TokenType.IDENTIFIER) or \
           any(self._match(t) for t in _expr_identifier_types if t != TokenType.IDENTIFIER):
            location = self._previous().location
            name = self._previous().value

            # Check for struct instantiation: Name{field: val, ...}
            # FIX: Only treat as struct instantiation if:
            # 1. Name looks like a type (PascalCase)
            # 2. AND we're NOT in a comparison context (e.g., while i < N * N {)
            # The check for comparison operators prevents false positives in conditions
            if (self._check(TokenType.LBRACE) or self._check(TokenType.COLON) or self._check(TokenType.INDENT)) and name[0].isupper():
                # internal-ref: `X {` direct na een range-einde (for i in 0..N {)
                # is NOOIT struct-instantiation — _parse_range eet `0..` en
                # laat de uppercase range-grens als identifier voor `{` achter.
                # Voordat de 20-token comparison-scan dit toevallig ving,
                # werd `for l in 0..NUM_LAYERS {` gerecoverd als struct-veld-
                # parse-error (Expected ':' after field name) en verloor de
                # gerecoverde AST stilletjes de lus-body.
                is_after_range = False
                scan_start_r = max(0, self.position - 3)
                for back in range(self.position - 1, scan_start_r - 1, -1):
                    if back < len(self.tokens) and self.tokens[back].type == TokenType.DOTDOT:
                        is_after_range = True
                        break
                    if back < len(self.tokens) and self.tokens[back].type not in (
                        TokenType.IDENTIFIER, TokenType.MATMUL, TokenType.TENSOR,
                        TokenType.MODEL, TokenType.INFER, TokenType.TRAIN,
                        TokenType.RPAREN, TokenType.RBRACKET
                    ):
                        break

                # Check if we're after a comparison operator — scan backwards up to 20 tokens
                # to handle expressions like "while i < N * N {" where the comparison
                # operator is more than 2 positions back
                is_after_comparison = False
                comparison_ops = (TokenType.LT, TokenType.GT, TokenType.LE, TokenType.GE,
                                  TokenType.EQ, TokenType.NE)
                scan_start = max(0, self.position - 20)
                for back in range(self.position - 1, scan_start - 1, -1):
                    if back < len(self.tokens) and self.tokens[back].type in comparison_ops:
                        is_after_comparison = True
                        break
                    # Stop if we hit a statement boundary (semicollon, RBRACE, DEDENT, etc.)
                    if back < len(self.tokens) and self.tokens[back].type in (
                        TokenType.SEMICOLON, TokenType.RBRACE, TokenType.DEDENT,
                        TokenType.LBRACE
                    ):
                        break

                if is_after_comparison or is_after_range:
                    # This is likely a comparison in a condition, NOT struct instantiation
                    return IdentifierNode(name, location)
                return self._parse_struct_instantiation(name, location)

            return IdentifierNode(name, location)

        # Number literal
        if self._match(TokenType.NUMBER):
            location = self._previous().location
            value_str = self._previous().value
            # Hex/binary/octal literal — check first, before float check,
            # because hex digits can contain 'e'/'E' (e.g. 0xDEADBEEF)
            if value_str.lower().startswith(('0x', '0b', '0o', '-0x', '-0b', '-0o')):
                value = int(value_str, 0)
            elif '.' in value_str or 'e' in value_str.lower():
                # Handle scientific notation (e.g., 1e-6, 1e3) and floats
                value = float(value_str)
            else:
                value = int(value_str)
            return NumberLiteralNode(value, location)

        # String literal
        if self._match(TokenType.STRING):
            location = self._previous().location
            return StringLiteralNode(self._previous().value, location)

        # Boolean literal
        if self._match(TokenType.TRUE):
            location = self._previous().location
            return BooleanLiteralNode(True, location)

        if self._match(TokenType.FALSE):
            location = self._previous().location
            return BooleanLiteralNode(False, location)

        # None literal
        if self._match(TokenType.NONE):
            location = self._previous().location
            return NoneLiteralNode(location)

        # Parenthesized expression
        if self._match(TokenType.LPAREN):
            # internal-ref: C-stijl prefix-cast `(type)expr` (bijv. `(float)w`).
            # Eerder werd `float` als identifier-expressie geparsed en de
            # `)w`-staart genegeerd → spook-reg `float` = 0 → stíél fout.
            # Herken: LPAREN gevolgd door een bekend primitief type-keyword
            # en direct daarna RPAREN, gevolgd door een expressie-start.
            # Dan is het een cast, geen grouping.
            if self._check(TokenType.IDENTIFIER) and self.position + 2 < len(self.tokens) \
                    and self.tokens[self.position + 1].type == TokenType.RPAREN:
                _tname = self._peek().value
                _known_cast_types = {
                    'float', 'f32', 'f64', 'double', 'int', 'i8', 'i16',
                    'i32', 'i64', 'int8', 'int16', 'int32', 'int64',
                    'bool', 'uint', 'u8', 'u16', 'u32', 'u64',
                }
                _next_after_rparen = self.tokens[self.position + 2].type
                _expr_starts = {
                    TokenType.IDENTIFIER, TokenType.NUMBER, TokenType.STRING,
                    TokenType.LPAREN, TokenType.TRUE, TokenType.FALSE,
                    TokenType.NONE, TokenType.LBRACKET, TokenType.FN,
                }
                if _tname in _known_cast_types and _next_after_rparen in _expr_starts:
                    self._advance()  # type-naam consumeren
                    self._advance()  # RPAREN consumeren
                    location = self._previous().location
                    operand = self._parse_expression()
                    return CastExpressionNode(operand, _tname, location)
            expr = self._parse_expression()
            self._consume(TokenType.RPAREN, "Expected ')' after expression")
            return expr

        # Array literal: [e1, e2, ...] or [value; count] (repeat syntax)
        if self._match(TokenType.LBRACKET):
            elements = []
            # Parse first element
            if not self._check(TokenType.RBRACKET) and not self._check(TokenType.EOF):
                first_elem = self._parse_expression()
                if first_elem is not None:
                    elements.append(first_elem)

                # Check for repeat syntax: [value; count]
                if self._match(TokenType.SEMICOLON):
                    count_expr = self._parse_expression()
                    self._consume(TokenType.RBRACKET, "Expected ']' after repeat count")
                    location = self._previous().location
                    # Evaluate count at compile time (must be a literal)
                    count = 0
                    if count_expr is not None:
                        if hasattr(count_expr, 'value') and isinstance(count_expr.value, int):
                            count = count_expr.value
                        else:
                            raise self._create_parser_error(
                                ErrorCode.UNEXPECTED_TOKEN,
                                f"Repeat count must be a literal integer",
                                self._previous().location,
                                []
                            )
                    # Expand: repeat the element 'count' times
                    if first_elem is not None:
                        elements = [first_elem] * count
                    return ArrayLiteralNode(elements, location)

                # Normal comma-separated list
                while self._match(TokenType.COMMA):
                    if self._check(TokenType.RBRACKET):
                        break  # trailing comma
                    elem = self._parse_expression()
                    if elem is not None:
                        elements.append(elem)

            self._consume(TokenType.RBRACKET, "Expected ']' after array elements")
            location = self._previous().location
            return ArrayLiteralNode(elements, location)

        # Dict/Map literal: {key: value, ...} or {}
        if self._check(TokenType.LBRACE):
            return self._parse_dict_literal()

        # Error: unexpected token
        token = self._peek()
        if token:
            location = token.location
            self._advance()  # IMPORTANT: Consume to avoid infinite loop
            
            # Create helpful error with suggestions
            error = self._create_parser_error(
                ErrorCode.UNEXPECTED_TOKEN,
                f"Unexpected token: {token.type.value}",
                location,
                [
                    ErrorSuggestion(
                        message="Check for syntax errors near this location",
                        confidence=0.7
                    )
                ]
            )
            raise error

        return None

    def _parse_struct_instantiation(self, struct_name: str, location: SourceLocation) -> Optional[ASTNode]:
        """Parse struct instantiation: {field: val} or Name:\n    field: val"""
        if self._check(TokenType.COLON):
            self._advance()
            closing = TokenType.DEDENT
        elif self._check(TokenType.INDENT):
            # Colon-indentation style: Name\n    field: val, ...
            # The INDENT is already the next token, just consume it
            closing = TokenType.DEDENT
        else:
            self._consume(TokenType.LBRACE, "Expected '{' or ':'")
            closing = TokenType.RBRACE
        field_values = {}
        kw = {TokenType.IDENTIFIER, TokenType.TYPE, TokenType.IN, TokenType.MATCH,
              TokenType.FOR, TokenType.CONST, TokenType.MODEL, TokenType.TRUE,
              TokenType.FALSE, TokenType.RETURN, TokenType.IF, TokenType.ELSE,
              TokenType.WHILE, TokenType.BREAK, TokenType.CONTINUE}
        while not self._check(closing) and not self._check(TokenType.EOF):
            if self._match(TokenType.NEWLINE) or self._match(TokenType.INDENT):
                continue
            if any(self._check(t) for t in kw):
                ft = self._advance()
            else:
                ft = self._consume_identifier_or_keyword("Expected field name")
            self._consume(TokenType.COLON, "Expected ':' after field name")
            fv = self._parse_expression()
            if fv:
                field_values[ft.value] = fv
            self._match(TokenType.COMMA)
            if self._check(TokenType.EOF):
                break
        if closing == TokenType.DEDENT:
            self._match(TokenType.DEDENT)
        else:
            self._consume(TokenType.RBRACE, "Expected '}'")
        return StructInstantiationNode(struct_name, field_values, location)


def parse_source_new(source: str, filename: str = "<source>", strict: bool = False) -> ProgramNode:
    """Parse Noodle source code into AST using new parser.

    strict=False (default): recovered AST teruggeven bij parse-errors
    (errors worden naar stderr geprint) — legacy gedrag.
    strict=True: bij parse-errors een SyntaxError raisen. Build-scripts
    MOETEN strict=True gebruiken: een gerecoverde AST mist stilletjes
    statements (internal-ref: 'from'/'to' parameters verdwenen uit codegen,
    24 graph-test fails zonder enige build-melding).
    """
    parser = NoodleParserNew(source, filename)
    result = parser.parse()
    # NOO-3455: keyword-argumenten + default-parameters op call-sites
    # (AST-pass, zuiver op de boom). Fouten worden bij de parse-errors
    # gevoegd, zodat strict=True ze als SyntaxError raiset.
    from .call_args import expand_call_arguments
    _kw_errors = expand_call_arguments(result)
    if _kw_errors:
        for _msg, _loc in _kw_errors:
            try:
                parser.errors.append(ParserError(_msg, location=_loc))
            except TypeError:
                parser.errors.append(ParserError(_msg))
    # Report any parse errors that were recovered from
    if parser.errors:
        import sys as _sys
        for err in parser.errors:
            loc = err.location if hasattr(err, 'location') else None
            loc_str = f" at line {loc.line}" if loc and hasattr(loc, 'line') else ""
            msg = err.message if hasattr(err, 'message') else str(err)
            print(f"[PARSE ERROR]{loc_str}: {msg}", file=_sys.stderr)
        if strict:
            first = parser.errors[0]
            floc = getattr(getattr(first, 'location', None), 'line', '?')
            fmsg = getattr(first, 'message', None) or str(first)
            raise SyntaxError(
                f"{filename}: {len(parser.errors)} parse error(s) "
                f"(eerste: line {floc}: {fmsg}). "
                f"Gerecoverde AST is ONBETROUWBAAR — statements kunnen ontbreken."
            )
    return result


def parse_file_new(filepath: str) -> ProgramNode:
    """Parse a Noodle file using new parser"""
    try:
        with open(filepath, encoding='utf-8') as f:
            source = f.read()
        return parse_source_new(source, filepath)
    except FileNotFoundError:
        error = ParserError(
            error_code=ErrorCode.INVALID_SYNTAX,
            message=f"File not found: {filepath}",
            location=SourceLocation(filepath, 0, 0, 0),
            severity="error",
            suggestions=[
                ErrorSuggestion(
                    message="Check that the file path is correct",
                    confidence=0.9
                )
            ],
            help_text="Make sure the file exists and the path is correct"
        )
        raise error from None


# ============================================================================
# CACHED PARSING FUNCTIONS (TICKET-321)
# ============================================================================

# Global cache for parsed ASTs
_parser_cache = None
_parser_cache_lock = None


def _init_cache():
    """Initialize the parser cache lazily."""
    global _parser_cache, _parser_cache_lock
    if _parser_cache is None:
        import threading
        from .ast_cache import ASTCache
        _parser_cache_lock = threading.Lock()
        with _parser_cache_lock:
            if _parser_cache is None:
                _parser_cache = ASTCache(
                    max_entries=500,
                    max_size_mb=50,
                    ttl_seconds=1800  # 30 minutes
                )
    return _parser_cache


def parse_source_cached(source: str, filename: str = "<source>") -> ProgramNode:
    """
    Parse Noodle source code with AST caching.
    
    Provides 10-50x speedup for repeated compilations of the same source.
    Uses checksum-based invalidation to ensure correctness.
    
    Args:
        source: Source code to parse
        filename: Filename for cache key and error messages
        
    Returns:
        ProgramNode AST (from cache if available, otherwise freshly parsed)
    """
    cache = _init_cache()
    ast, cache_hit = cache.get_or_parse(source, filename, parse_source_new)
    return ast


def parse_file_cached(filepath: str) -> ProgramNode:
    """
    Parse a Noodle file with AST caching.
    
    Provides 10-50x speedup for repeated compilations of the same file.
    Uses checksum-based invalidation to detect file changes.
    
    Args:
        filepath: Path to Noodle source file
        
    Returns:
        ProgramNode AST (from cache if available, otherwise freshly parsed)
    """
    try:
        with open(filepath, encoding='utf-8') as f:
            source = f.read()
        return parse_source_cached(source, filepath)
    except FileNotFoundError:
        error = ParserError(
            error_code=ErrorCode.INVALID_SYNTAX,
            message=f"File not found: {filepath}",
            location=SourceLocation(filepath, 0, 0, 0),
            severity="error",
            suggestions=[
                ErrorSuggestion(
                    message="Check that the file path is correct",
                    confidence=0.9
                )
            ],
            help_text="Make sure the file exists and the path is correct"
        )
        raise error from None


def get_parser_cache_stats():
    """Get statistics for the parser AST cache."""
    cache = _init_cache()
    return cache.get_stats()


def clear_parser_cache():
    """Clear the parser AST cache."""
    global _parser_cache
    if _parser_cache is not None:
        with _parser_cache_lock:
            if _parser_cache is not None:
                _parser_cache.clear()
