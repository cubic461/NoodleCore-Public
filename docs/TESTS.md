# Testbank (tests/)

Automatisch gegeneneerde inventaris van 84 testbestanden.
Draaien: `python -m pytest tests/ -v` (zie CONTRIBUTING.md).

| test | KB | wat (docstring) |
|---|---|---|
| `test_actor_extra` | 54 | Extra tests for typecheck.py and type_system.py to improve coverage. |
| `test_adaptive_router_basic` | 1 |  |
| `test_array_ops_basic` | 3 | Array Operations Basic Tests |
| `test_ast_nodes_basic` | 9 | Test Suite::Tests - test_ast_nodes_basic.py |
| `test_attention_basic` | 2 |  |
| `test_batch_executor_basic` | 1 |  |
| `test_branchless_select` | 4 | Test for branchless select instruction in LLVM IR generator. |
| `test_bytecode_engine_extra` | 2 |  |
| `test_closure_manager_basic` | 1 |  |
| `test_code_generator_basic` | 1 |  |
| `test_concurrent_basic` | 2 |  |
| `test_control_flow_basic` | 1 |  |
| `test_control_flow_runtime_basic` | 1 |  |
| `test_converter` | 19 | Tests for NoodleCore AI Model Converter |
| `test_converter_basic` | 0 |  |
| `test_decorator_basic` | 8 | Test Suite::Tests - test_decorator_basic.py |
| `test_error_handler_basic` | 2 |  |
| `test_event_system_basic` | 2 |  |
| `test_exception_handler_basic` | 3 |  |
| `test_ffi` | 53 | Comprehensive tests for noodle_lang.ffi module |
| `test_ffi_advanced` | 16 | Advanced tests for ffi.py to improve coverage. |
| `test_ffi_basic` | 1 |  |
| `test_ffi_callback_lifetime` | 22 | Tests for FFI Callback Lifetime Management |
| `test_ffi_extra` | 5 | Extra tests for ffi.py to improve coverage. |
| `test_ffi_only` | 35 | Test suite for FFI (Foreign Function Interface) module |
| `test_ffi_thread_safety` | 23 | TICKET-268: FFI Thread Safety Tests |
| `test_final_suite` | 7 | Final Test Suite |
| `test_function_def_basic` | 1 |  |
| `test_function_dispatch_basic` | 2 |  |
| `test_gc` | 42 | Noodle Lang Garbage Collector Tests |
| `test_gc_basic` | 1 |  |
| `test_generics_basic` | 7 | Generic Types Basic Tests |
| `test_global_value_basic` | 2 |  |
| `test_import_resolver_basic` | 5 | Test Suite::Import Resolver - test_import_resolver_basic.py |
| `test_io_ops_basic` | 2 |  |
| `test_ir_generator_basic` | 1 |  |
| `test_kernel_fusion_basic` | 1 |  |
| `test_lexer_basic` | 1 |  |
| `test_llvm_backend` | 26 | Comprehensive Unit Tests for LLVM Backend (nir_to_llvm.py) |
| `test_llvm_generator` | 75 | Comprehensive Unit Tests for LLVM IR Generator |
| `test_macro_basic` | 1 |  |
| `test_math_ops_basic` | 3 |  |
| `test_memory_manager_v2_basic` | 7 | Memory Manager v2 Basic Tests |
| `test_memory_pool_basic` | 2 |  |
| `test_module_loader_basic` | 5 | Test Suite::Module Loader - test_module_loader_basic.py |
| `test_namespace_basic` | 1 |  |
| `test_native_runtime_basic` | 1 |  |
| `test_nc_to_nir` | 6 | Tests for NC → NIR Converter |
| `test_nir_e2e` | 20 | End-to-End NIR Pipeline Integration Tests |
| `test_nir_generator` | 4 | Tests for NIR Generator |
| `test_nir_instructions` | 39 | Comprehensive tests for NIR instruction types |
| `test_nir_interpreter` | 40 | Comprehensive Unit Tests for NIR Interpreter |
| `test_nir_optimizer` | 5 | Tests for NIR Optimizer |
| `test_nir_parser` | 55 | Comprehensive unit tests for NIR Parser |
| `test_nir_pipeline` | 5 | Integration tests for NIR Pipeline |
| `test_nir_simd` | 33 | Comprehensive tests for NIR SIMD (Single Instruction Multiple Data) operations |
| `test_null_checks` | 1 | Test for TICKET-200: Null Check Audit |
| `test_object_system_basic` | 7 | Object System Basic Tests |
| `test_optimizer_basic` | 1 |  |
| `test_parser` | 35 | Test Suite::Noodle Parser - test_parser.py |
| `test_parser_core_basic` | 1 |  |
| `test_parser_extra` | 16 | Test Suite::Noodle Parser Extra - test_parser_extra.py |
| `test_parser_silent_failures` | 22 | Test Parser Silent Failures - test_parser_silent_failures.py |
| `test_pattern_matching_basic` | 3 |  |
| `test_runtime` | 41 | Unit Tests for NIR Runtime |
| `test_runtime_executor_basic` | 1 |  |
| `test_semantic_analyzer_basic` | 2 |  |
| `test_simd_codegen_integration` | 15 | test_simd_codegen_integration.py - Test SIMD codegen integration |
| `test_stack_frame_basic` | 2 |  |
| `test_stdlib_basic` | 1 |  |
| `test_string_llvm_gen` | 3 | Test to verify that functions with string return types generate correct LLVM IR. |
| `test_string_methods` | 11 | Noodle Lang::String Methods Test - test_string_methods.py |
| `test_string_ops_basic` | 3 |  |
| `test_string_return_fix` | 2 | Test to verify that string return types are correctly mapped to i8* in LLVM IR. |
| `test_symbol_table_basic` | 1 |  |
| `test_tensors_basic` | 1 |  |
| `test_ticket151` | 5 | Comprehensive test suite for nested field access (TICKET-151) |
| `test_trait_basic` | 4 |  |
| `test_transformer_basic` | 2 |  |
| `test_type_inference_ast` | 23 | Tests for AST type inference in type_inference.py. |
| `test_type_inference_extra` | 19 | Extra tests for type_inference.py to improve coverage. |
| `test_type_system_basic` | 1 |  |
| `test_typecheck_extra` | 7 | Tests for typecheck.py - Type Checking Module |
| `test_vectors_basic` | 1 |  |

## Met- en gereedschap

| bestand | KB | wat |
|---|---|---|
| `tests/benchmarks/bench_nir` | 26 | NIR-prestatiebenchmarks |
| `src/stdlib_nc/benchmark_python_comparison` | 10 | NC-vs-Python vergelijking |
| `src/stdlib_nc/benchmark_python_dict` | 4 | dict-benchmark vs Python |
| `tests/doc_feitencheck` | 6 | docs→code feiten-gate |
| `tests/doc_dekkingscheck` | 3 | code→docs dekkings-gate |
| `tests/gap_analysis` | 5 | gapanalyse |
