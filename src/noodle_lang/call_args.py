"""NOO-3455: keyword-argumenten + default-parameters op call-sites (AST-pass).

NC-bron (pprint.nc, reprlib.nc):
    pub fn pformat(value, indent = null, width = null, ..., compact = null) { ... }
    let formatted = pformat(value, compact: true)

De parser levert `naam: expr` in een call-argumentlijst als KeywordArgNode.
Deze pass her schrijft ELKE directe call `f(...)` waarvan `f` in dezelfde
TU (top-level FunctionDefinitionNode) gedefinieerd is naar een volledige
positionele argumentlijst:

  1. positionele args vullen de slots van links;
  2. keyword-args (`naam: expr`) landen op de parameter met die naam
     (onbekende naam / dubbele bezetting = fout, geen stille aanpassing);
  3. ontbrekende slots worden gevuld met de default-expressie van de
     parameter (kopie); een slot zonder default = fout "missing argument".

Calls naar onbekende callees (extern/builtin/indirect) worden niet
aangeraakt, behalve dat een KeywordArgNode daar uitgepakt wordt naar zijn
waarde (de waarde is dan de positionele betekenis).

De pass is puur op AST-niveau: NIR/c-codegen zien alleen een volledige
positionele CallInst. Toegepast in parse_source_new (vóór de return).
"""
import copy
from typing import Any, List, Tuple


def _is_fn_def(node: Any) -> bool:
    return type(node).__name__ == 'FunctionDefinitionNode' and getattr(node, 'parameters', None) is not None


def _is_kwarg(node: Any) -> bool:
    return type(node).__name__ == 'KeywordArgNode'


# NC-builtins (nc_to_c._NC_BUILTIN_FUNCS + runtime-signaturen): een lokale
# `fn range(...)` met dezelfde naam schaduwt de builtin NIET voor calls zonder
# keyword-argumenten (die blijven builtin-calls, arity-afhandeling daar).
_NC_BUILTIN_NAMES = frozenset({
    'range', 'len', 'print', 'append', 'push', 'pop', 'str', 'to_string',
    'to_int', 'to_float', 'dict', 'list', 'set', 'get',
})


def expand_call_arguments(program: Any) -> List[Tuple[str, Any]]:
    """Her schrijft call-argumentlijsten in-place. Geeft fouten terug
    als lijst (message, locatie) — de aanroeper beslist of dat een
    SyntaxError wordt (strict) of een recovery-melding."""
    errors: List[Tuple[str, Any]] = []
    sigs = {}
    for st in getattr(program, 'statements', []) or []:
        if _is_fn_def(st) and getattr(st, 'name', None):
            sigs.setdefault(st.name, st.parameters)

    def visit(root: Any) -> None:
        # iteratief + id()-visited: de AST bevat gedeelde subbomen (en kan
        # cycli bevatten), recursie loopt daar op vast.
        seen = set()
        stack = [root]
        while stack:
            node = stack.pop()
            if node is None or isinstance(node, (str, bytes, int, float, bool)):
                continue
            if isinstance(node, (list, tuple)):
                stack.extend(node)
                continue
            if isinstance(node, dict):
                stack.extend(node.values())
                continue
            if not hasattr(node, '__dict__'):
                continue
            _id = id(node)
            if _id in seen:
                continue
            seen.add(_id)
            if type(node).__name__ == 'FunctionCallNode':
                _rewrite(node)
            for k, v in vars(node).items():
                if k != 'location':
                    stack.append(v)

    def _rewrite(call: Any) -> None:
        args = list(call.arguments)
        has_kw = any(_is_kwarg(a) for a in args)
        callee = call.callee
        name = getattr(callee, 'name', None) if type(callee).__name__ == 'IdentifierNode' else None
        params = sigs.get(name) if name else None
        if not params:
            if has_kw:
                call.arguments = [a.value if _is_kwarg(a) else a for a in args]
            return
        if not has_kw and len(args) == len(params):
            return
        if not has_kw and (name in _NC_BUILTIN_NAMES or not any(
                getattr(p, 'default_value', None) is not None for p in params)):
            # Geen keywords en geen defaults in de signatuur: dit is geen
            # kwargs/defaults-geval (bijv. een lokale `fn range(val, min, max)`
            # naast de builtin `range(0, n)`); de bestaande arity-afhandeling
            # blijft de eigenaar van die call.
            return
        slots: List[Any] = [None] * len(params)
        n_pos = 0
        for a in args:
            if _is_kwarg(a):
                idx = next((i for i, p in enumerate(params) if p.name == a.name), None)
                if idx is None:
                    errors.append((f"unknown keyword argument '{a.name}' in call to '{name}'", a.location))
                    return
                if slots[idx] is not None:
                    errors.append((f"duplicate argument '{a.name}' in call to '{name}'", a.location))
                    return
                slots[idx] = a.value
            else:
                if n_pos >= len(params):
                    # over-arity: laat de bestaande arity-check rapporteren
                    return
                slots[n_pos] = a
                n_pos += 1
        for i in range(len(params)):
            if slots[i] is None:
                dv = getattr(params[i], 'default_value', None)
                if dv is None:
                    errors.append((f"missing argument '{params[i].name}' in call to '{name}'", call.location))
                    return
                slots[i] = copy.deepcopy(dv)
        call.arguments = slots

    visit(program)
    return errors
