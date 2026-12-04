#!/usr/bin/env python3
"""
Noodle Lang::FFI - Foreign Function Interface
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Complete ctypes wrapper voor FFI (Foreign Function Interface)

Features:
- Library loading (.dll, .so, .dylib)
- Function calling met type conversion
- Struct definitions
- Callback support
- Memory management
- Nederlandse error messages

Usage:
    from ffi import FFI, ffi_load, ffi_call, ffi_struct, ffi_callback
    
    # Method 1: Class-based
    ffi = FFI()
    lib = ffi.load_library("msvcrt.dll")
    result = ffi.call_function(lib, "printf", [b"Hello %s!\n", b"World"], int)
    
    # Method 2: Convenience functions
    lib = ffi_load("msvcrt.dll")
    result = ffi_call(lib, "printf", b"Hello!\n")
"""

import ctypes
from ctypes import (
    c_int, c_uint, c_long, c_ulong, c_float, c_double,
    c_char, c_char_p, c_void_p, c_bool, c_size_t, c_wchar, c_wchar_p,
    POINTER, pointer, byref, cast, Structure,
    CDLL, PyDLL, CFUNCTYPE, py_object, addressof,
    c_int8, c_uint8, c_int16, c_uint16, c_int32, c_uint32,
    c_int64, c_uint64, c_ssize_t, create_string_buffer, create_unicode_buffer,
    memmove, memset, sizeof, alignment
)
from typing import Any, Callable, List, Dict, Tuple, Optional, Union, Type
import platform
import os
import sys
import weakref
import atexit
import threading
from functools import wraps
from contextlib import contextmanager
import uuid


# =============================================================================
# EXCEPTIES
# =============================================================================

class FoutFFI(Exception):
    """Basis FFI fout"""
    pass


class FoutLibraryNietGevonden(FoutFFI):
    """Library bestand niet gevonden"""
    pass


class FoutFunctieNietGevonden(FoutFFI):
    """Functie niet gevonden in library"""
    pass


class FoutOngeldigType(FoutFFI):
    """Ongeldig type voor conversie"""
    pass


class FoutMemory(FoutFFI):
    """Memory management fout"""
    pass


class FoutCallback(FoutFFI):
    """Callback fout"""
    pass


class FoutCallbackLifetime(FoutFFI):
    """Callback lifetime fout (dangling pointer, expired callback)"""
    pass


# =============================================================================
# CALLBACK LIFETIME MANAGEMENT
# =============================================================================

class CallbackInfo:
    """
    Houdt informatie bij over een geregistreerde callback.
    
    Attributes:
        callback_id: Unieke identifier voor de callback
        cfunc: De ctypes CFUNCTYPE wrapper
        original_fn: De originele Python functie
        arg_types: Lijst van argument types
        return_type: Return type
        created_at: Tijdstip van aanmaaking
        context: Optionele context data
        ref_count: Aantal keren dat callback actief gebruikt wordt
    """
    
    def __init__(
        self,
        callback_id: str,
        cfunc: CFUNCTYPE,
        original_fn: Callable,
        arg_types: List[type],
        return_type: Optional[type],
        context: Any = None
    ):
        self.callback_id = callback_id
        self.cfunc = cfunc
        self.original_fn = original_fn
        self.arg_types = arg_types
        self.return_type = return_type
        self.created_at = sys.float_info.max  # Will be set properly
        self.context = context
        self.ref_count = 0
        self._is_expired = False
        self._lock = threading.Lock()
    
    def increment_ref(self) -> None:
        """Verhoog referentie teller"""
        with self._lock:
            self.ref_count += 1
    
    def decrement_ref(self) -> int:
        """Verlaag referentie teller, geeft nieuwe waarde terug"""
        with self._lock:
            self.ref_count = max(0, self.ref_count - 1)
            return self.ref_count
    
    def is_in_use(self) -> bool:
        """Check of callback nog in gebruik is"""
        with self._lock:
            return self.ref_count > 0
    
    def mark_expired(self) -> None:
        """Markeer callback als verlopen"""
        with self._lock:
            self._is_expired = True
    
    def is_expired(self) -> bool:
        """Check of callback verlopen is"""
        with self._lock:
            return self._is_expired
    
    def safe_call(self, *args) -> Any:
        """
        Roep callback veilig aan met reference tracking.
        
        Raises:
            FoutCallbackLifetime: Als callback verlopen is
        """
        if self.is_expired():
            raise FoutCallbackLifetime(
                f"Callback {self.callback_id} is verlopen en kan niet meer worden aangeroepen"
            )
        
        self.increment_ref()
        try:
            return self.cfunc(*args)
        finally:
            self.decrement_ref()


class CallbackRegistry:
    """
    Centrale registry voor FFI callbacks met lifetime management.
    
    Features:
    - Thread-safe callback registratie en cleanup
    - Reference counting voor actieve callbacks
    - Automatische cleanup bij FFI instance destructie
    - Context manager support voor scoped callbacks
    - Weak reference tracking
    
    Usage:
        registry = CallbackRegistry()
        
        # Registreer callback
        cb_id = registry.register(my_func, [c_int], c_int)
        
        # Gebruik callback
        cfunc = registry.get_cfunc(cb_id)
        
        # Unregister als klaar
        registry.unregister(cb_id)
        
        # Of gebruik context manager:
        with registry.scoped_callback(my_func, [c_int], c_int) as cb:
            cfunc = cb.cfunc
            # ... gebruik callback
        # Automatisch unregistered bij exit
    """
    
    def __init__(self):
        self._callbacks: Dict[str, CallbackInfo] = {}
        self._cfunc_to_id: Dict[int, str] = {}  # address -> id mapping
        self._weak_refs: Dict[str, weakref.ref] = {}  # For tracking original functions
        self._lock = threading.RLock()
        self._context_stack: List[str] = []  # Stack van actieve context callbacks
        atexit.register(self.cleanup_all)
    
    def register(
        self,
        fn: Callable,
        arg_types: List[type],
        return_type: Optional[type],
        context: Any = None
    ) -> str:
        """
        Registreer een nieuwe callback.
        
        Args:
            fn: Python functie om als callback te gebruiken
            arg_types: Lijst van ctypes argument types
            return_type: Return type (None voor void)
            context: Optionele context data
        
        Returns:
            Unieke callback ID
        
        Raises:
            FoutCallback: Als fn niet callable is
        """
        if not callable(fn):
            raise FoutCallback(f"Functie is niet callable: {fn}")
        
        # Parse types
        parsed_arg_types = self._parse_types(arg_types)
        parsed_return = self._parse_type(return_type) if return_type else None
        
        # Maak callback type
        try:
            callback_type = CFUNCTYPE(parsed_return, *parsed_arg_types)
        except Exception as e:
            raise FoutCallback(f"Kan callback type niet maken: {e}")
        
        # Wrap functie met error handling
        @callback_type
        def wrapper(*args):
            try:
                result = fn(*args)
                # Return raw value, niet ctypes wrapper
                # ctypes zal automatisch converteren
                if result is None:
                    return None
                # Voor int return types, zorg dat we een plain int teruggeven
                if return_type in (int, c_int, c_long, c_int32, c_int64, 
                                   c_uint, c_ulong, c_uint32, c_uint64,
                                   "int", "long", "int32_t", "int64_t"):
                    return int(result) if not isinstance(result, int) else result
                # Voor float return types
                if return_type in (float, c_float, c_double, "float", "double"):
                    return float(result) if not isinstance(result, float) else result
                return result
            except Exception as e:
                import traceback
                print(f"FFI Callback fout in {getattr(fn, '__name__', 'unknown')}: {e}")
                traceback.print_exc()
                if return_type in (int, c_int, c_long, c_int32, c_int64, 
                                   c_uint, c_ulong, c_uint32, c_uint64,
                                   "int", "long"):
                    return 0
                return None
        
        # Genereer uniek ID
        callback_id = str(uuid.uuid4())
        
        # Maak CallbackInfo
        info = CallbackInfo(
            callback_id=callback_id,
            cfunc=wrapper,
            original_fn=fn,
            arg_types=parsed_arg_types,
            return_type=parsed_return,
            context=context
        )
        
        # Registreer
        with self._lock:
            self._callbacks[callback_id] = info
            self._cfunc_to_id[addressof(wrapper)] = callback_id
            
            # Weak reference naar originele functie (indien mogelijk)
            try:
                self._weak_refs[callback_id] = weakref.ref(fn)
            except TypeError:
                # Niet alle objecten ondersteunen weak references
                pass
        
        return callback_id
    
    def unregister(self, callback_id: str, force: bool = False) -> bool:
        """
        Unregister een callback.
        
        Args:
            callback_id: ID van te verwijderen callback
            force: Als True, forceer verwijdering zelfs als in gebruik
        
        Returns:
            True als succesvol verwijderd
        
        Raises:
            FoutCallbackLifetime: Als callback in gebruik is en force=False
        """
        with self._lock:
            if callback_id not in self._callbacks:
                return False
            
            info = self._callbacks[callback_id]
            
            # Check of callback nog in gebruik is
            if info.is_in_use() and not force:
                raise FoutCallbackLifetime(
                    f"Callback {callback_id} is nog in gebruik en kan niet worden verwijderd. "
                    f"Gebruik force=True om geforceerd te verwijderen."
                )
            
            # Markeer als verlopen
            info.mark_expired()
            
            # Verwijder uit registries
            del self._callbacks[callback_id]
            
            if callback_id in self._weak_refs:
                del self._weak_refs[callback_id]
            
            # Verwijder address mapping
            try:
                addr = addressof(info.cfunc)
                if addr in self._cfunc_to_id:
                    del self._cfunc_to_id[addr]
            except:
                pass
            
            return True
    
    def get_cfunc(self, callback_id: str) -> Optional[CFUNCTYPE]:
        """
        Krijg de ctypes functie voor een callback ID.
        
        Args:
            callback_id: ID van de callback
        
        Returns:
            CFUNCTYPE instantie of None als niet gevonden
        """
        with self._lock:
            info = self._callbacks.get(callback_id)
            if info and not info.is_expired():
                return info.cfunc
        return None
    
    def get_info(self, callback_id: str) -> Optional[CallbackInfo]:
        """Krijg volledige info voor een callback ID"""
        with self._lock:
            return self._callbacks.get(callback_id)
    
    def is_registered(self, callback_id: str) -> bool:
        """Check of callback ID geregistreerd is"""
        with self._lock:
            return callback_id in self._callbacks and not self._callbacks[callback_id].is_expired()
    
    def is_valid(self, cfunc: CFUNCTYPE) -> bool:
        """
        Check of een ctypes functie nog geldig is (niet verlopen).
        
        Args:
            cfunc: ctypes CFUNCTYPE instantie
        
        Returns:
            True als callback nog geldig is
        """
        try:
            addr = addressof(cfunc)
            with self._lock:
                callback_id = self._cfunc_to_id.get(addr)
                if callback_id:
                    info = self._callbacks.get(callback_id)
                    return info is not None and not info.is_expired()
        except:
            pass
        return False
    
    def get_callback_id(self, cfunc: CFUNCTYPE) -> Optional[str]:
        """Krijg callback ID voor een ctypes functie"""
        try:
            addr = addressof(cfunc)
            with self._lock:
                return self._cfunc_to_id.get(addr)
        except:
            return None
    
    @contextmanager
    def scoped_callback(
        self,
        fn: Callable,
        arg_types: List[type],
        return_type: Optional[type],
        context: Any = None
    ):
        """
        Context manager voor automatisch scoped callback cleanup.
        
        Args:
            fn: Python functie
            arg_types: Argument types
            return_type: Return type
            context: Optionele context
        
        Yields:
            CallbackInfo instantie
        
        Voorbeeld:
            with registry.scoped_callback(my_func, [c_int], c_int) as info:
                cfunc = info.cfunc
                # Geef cfunc door aan C code
                lib.register_callback(cfunc)
            # Callback automatisch gecleaned bij exit
        """
        callback_id = self.register(fn, arg_types, return_type, context)
        info = self.get_info(callback_id)
        
        self._context_stack.append(callback_id)
        
        try:
            yield info
        finally:
            self._context_stack.pop()
            # Unregister met force als we in cleanup zijn
            try:
                self.unregister(callback_id, force=True)
            except:
                pass
    
    def cleanup_all(self) -> int:
        """
        Cleanup alle geregistreerde callbacks.
        
        Returns:
            Aantal gecleanede callbacks
        """
        count = 0
        with self._lock:
            # Markeer alle callbacks als verlopen
            for info in self._callbacks.values():
                info.mark_expired()
            
            count = len(self._callbacks)
            self._callbacks.clear()
            self._cfunc_to_id.clear()
            self._weak_refs.clear()
        
        return count
    
    def cleanup_expired(self) -> int:
        """
        Cleanup callbacks waarvan de originele functie garbage collected is.
        
        Returns:
            Aantal gecleanede callbacks
        """
        count = 0
        with self._lock:
            to_remove = []
            
            for callback_id, weak_ref in self._weak_refs.items():
                if weak_ref() is None:
                    # Originele functie is weg
                    to_remove.append(callback_id)
            
            for callback_id in to_remove:
                try:
                    self.unregister(callback_id, force=True)
                    count += 1
                except:
                    pass
        
        return count
    
    def get_stats(self) -> Dict[str, Any]:
        """
        Krijg statistieken over geregistreerde callbacks.
        
        Returns:
            Dict met statistieken
        """
        with self._lock:
            total = len(self._callbacks)
            in_use = sum(1 for info in self._callbacks.values() if info.is_in_use())
            expired = sum(1 for info in self._callbacks.values() if info.is_expired())
            
            return {
                "total_registered": total,
                "in_use": in_use,
                "expired": expired,
                "active": total - expired,
                "context_depth": len(self._context_stack),
            }
    
    def _parse_types(self, types: List[Any]) -> List[type]:
        """Parse lijst van types naar ctypes types"""
        parsed = []
        for t in types:
            if isinstance(t, str):
                p = _parse_type(t)
                if p:
                    parsed.append(p)
                else:
                    raise FoutOngeldigType(f"Ongeldig argument type: {t}")
            elif hasattr(t, '_type_') or t in (c_char_p, c_void_p, c_wchar_p):
                parsed.append(t)
            else:
                raise FoutOngeldigType(f"Ongeldig argument type: {t}")
        return parsed
    
    def _parse_type(self, t: Any) -> Optional[type]:
        """Parse enkele type naar ctypes type"""
        if t is None:
            return None
        if isinstance(t, str):
            return _parse_type(t)
        if hasattr(t, '_type_') or t in (c_char_p, c_void_p, c_wchar_p):
            return t
        return None


# =============================================================================
# TYPE MAPPINGS
# =============================================================================

# Python type naar ctypes mapping
TYPE_MAP: Dict[type, type] = {
    int: c_int64,
    float: c_double,
    bool: c_bool,
    bytes: c_char_p,
    str: c_wchar_p,
    type(None): c_void_p,
}

# Naam naar ctypes mapping
NAAR_CTYPE: Dict[str, type] = {
    # Void
    "void": None,
    "void*": c_void_p,
    
    # Integer types
    "char": c_char,
    "signed char": c_char,
    "unsigned char": c_uint8,
    "byte": c_uint8,
    "short": c_int16,
    "short int": c_int16,
    "unsigned short": c_uint16,
    "unsigned short int": c_uint16,
    "int": c_int,
    "signed int": c_int,
    "unsigned int": c_uint,
    "unsigned": c_uint,
    "long": c_long,
    "long int": c_long,
    "signed long": c_long,
    "unsigned long": c_ulong,
    "unsigned long int": c_ulong,
    "long long": c_int64,
    "long long int": c_int64,
    "signed long long": c_int64,
    "unsigned long long": c_uint64,
    
    # Fixed-width integers
    "int8_t": c_int8,
    "uint8_t": c_uint8,
    "int16_t": c_int16,
    "uint16_t": c_uint16,
    "int32_t": c_int32,
    "uint32_t": c_uint32,
    "int64_t": c_int64,
    "uint64_t": c_uint64,
    "intptr_t": c_ssize_t,
    "uintptr_t": c_size_t,
    
    # Size types
    "size_t": c_size_t,
    "ssize_t": c_ssize_t,
    "ptrdiff_t": c_ssize_t,
    
    # Float types
    "float": c_float,
    "double": c_double,
    "long double": c_double,  # Python heeft geen long double
    
    # Character types
    "wchar_t": c_wchar,
    "char16_t": c_uint16,
    "char32_t": c_uint32,
    
    # Pointer types
    "char*": c_char_p,
    "const char*": c_char_p,
    "wchar_t*": c_wchar_p,
    "const wchar_t*": c_wchar_p,
    "void*": c_void_p,
    "const void*": c_void_p,
    "c_void_p": c_void_p,
    
    # Boolean
    "bool": c_bool,
    "_Bool": c_bool,
}

# Ctches naar Python mapping (voor return values)
CTYPE_NAAR_PY: Dict[type, Callable] = {
    c_char: lambda x: chr(x.value) if x else None,
    c_wchar: lambda x: x.value if x else None,
    c_char_p: lambda x: x.decode('utf-8', errors='replace') if x else None,
    c_wchar_p: lambda x: x if x else None,
    c_void_p: lambda x: x if x else 0,
    c_bool: lambda x: bool(x.value) if x else False,
    c_int: lambda x: int(x.value) if hasattr(x, 'value') else int(x),
    c_uint: lambda x: int(x.value) if hasattr(x, 'value') else int(x),
    c_long: lambda x: int(x.value) if hasattr(x, 'value') else int(x),
    c_ulong: lambda x: int(x.value) if hasattr(x, 'value') else int(x),
    c_float: lambda x: float(x.value) if hasattr(x, 'value') else float(x),
    c_double: lambda x: float(x.value) if hasattr(x, 'value') else float(x),
}


# =============================================================================
# HELPER FUNCTIES
# =============================================================================

def _parse_type(type_naam: str) -> Optional[type]:
    """
    Parse type naam naar ctypes type
    
    Ondersteunt:
    - Basis types: int, float, char, void*
    - Pointer notaties: int*, float*
    - Array notaties: int[10]
    """
    type_naam = type_naam.strip()
    
    # Directe lookup
    if type_naam in NAAR_CTYPE:
        return NAAR_CTYPE[type_naam]
    
    # Pointer suffix (int* -> POINTER(c_int))
    if type_naam.endswith('*'):
        base = type_naam[:-1].strip()
        if base in NAAR_CTYPE:
            base_type = NAAR_CTYPE[base]
            if base_type:
                return POINTER(base_type)
        # Fallback naar void pointer
        return c_void_p
    
    # Pointer prefix (*int -> POINTER(c_int))
    if type_naam.startswith('*'):
        base = type_naam[1:].strip()
        base_type = _parse_type(base)
        if base_type:
            return POINTER(base_type)
        return c_void_p
    
    # Array notatie (int[10] -> c_int * 10)
    import re
    match = re.match(r'(.+)\[(\d+)\]$', type_naam)
    if match:
        base = match.group(1).strip()
        count = int(match.group(2))
        base_type = _parse_type(base)
        if base_type:
            return base_type * count
    
    # Const prefix verwijderen
    if type_naam.startswith('const '):
        return _parse_type(type_naam[6:])
    
    # Signed/unsigned prefix
    if type_naam.startswith('signed '):
        return _parse_type(type_naam[7:])
    if type_naam.startswith('unsigned '):
        return _parse_type(type_naam[9:])
    
    # Unknown type
    return None


def _converteer_naar_c(waarde: Any, type_hint: Optional[type] = None) -> Any:
    """
    Converteer Python waarde naar ctypes waarde
    """
    if waarde is None:
        return None
    
    # Al ctypes type
    if hasattr(waarde, '_type_'):
        return waarde
    
    # bytes -> direct doorgeven
    if isinstance(waarde, bytes):
        return waarde
    
    # str -> bytes voor char*
    if isinstance(waarde, str):
        return waarde.encode('utf-8')
    
    # bool -> c_bool
    if isinstance(waarde, bool):
        return c_bool(waarde)
    
    # int -> c_int64 (of type_hint)
    if isinstance(waarde, int):
        if type_hint:
            return type_hint(waarde)
        return c_int64(waarde)
    
    # float -> c_double
    if isinstance(waarde, float):
        if type_hint:
            return type_hint(waarde)
        return c_double(waarde)
    
    # list/tuple -> array conversie
    if isinstance(waarde, (list, tuple)):
        if type_hint and hasattr(type_hint, '_length_'):
            # Array type
            arr = type_hint()
            for i, v in enumerate(waarde[:len(arr)]):
                arr[i] = v
            return arr
        # Default naar bytes als mogelijk
        try:
            return bytes(waarde)
        except:
            pass
    
    # Pointer
    if isinstance(waarde, int) and type_hint == c_void_p:
        return c_void_p(waarde)
    
    return waarde


def _converteer_naar_python(waarde: Any, doel_type: Optional[type] = None) -> Any:
    """
    Converteer ctypes waarde naar Python waarde
    """
    if waarde is None:
        return None
    
    # Basis ctypes types
    if isinstance(waarde, (c_int, c_uint, c_long, c_ulong, c_int64, c_uint64,
                           c_int32, c_uint32, c_int16, c_uint16, c_int8, c_uint8,
                           c_size_t, c_ssize_t)):
        return waarde.value if hasattr(waarde, 'value') else int(waarde)
    
    if isinstance(waarde, (c_float, c_double)):
        return waarde.value if hasattr(waarde, 'value') else float(waarde)
    
    if isinstance(waarde, c_bool):
        return bool(waarde.value) if hasattr(waarde, 'value') else bool(waarde)
    
    if isinstance(waarde, c_char):
        raw = waarde.value
        # Null-contract: geen waarde of NUL-byte (b'\x00' is truthy!) -> None (NOO-1557)
        if not raw or raw == b'\x00':
            return None
        return raw.decode('ascii', errors='replace')
    
    if isinstance(waarde, c_wchar):
        return waarde.value
    
    if isinstance(waarde, c_char_p):
        if waarde.value:
            return waarde.value.decode('utf-8', errors='replace')
        return None
    
    if isinstance(waarde, c_wchar_p):
        return waarde.value
    
    if isinstance(waarde, c_void_p):
        return waarde.value if waarde.value else 0
    
    # POINTER types
    if hasattr(waarde, 'contents'):
        return _converteer_naar_python(waarde.contents, doel_type)
    
    # Array types
    if hasattr(waarde, '_type_') and hasattr(waarde, '__len__'):
        return list(waarde)
    
    # Structure
    if isinstance(waarde, Structure):
        return {field[0]: getattr(waarde, field[0]) for field in waarde._fields_}
    
    # Default: retourneer als-is
    return waarde


def _vind_library(naam: str) -> str:
    """
    Vind library pad op basis van naam
    
    Ondersteunt automatische platform-specifieke extensies:
    - Windows: .dll
    - Linux: .so
    - macOS: .dylib
    """
    systeem = platform.system()
    
    # Als pad al bestaat, direct teruggeven
    if os.path.exists(naam):
        return naam
    
    # Absolute paden proberen
    if os.path.isabs(naam):
        raise FoutLibraryNietGevonden(f"Library niet gevonden: {naam}")
    
    # Platform-specifieke zoeklogica
    if systeem == "Windows":
        extensies = ['.dll', '.DLL', '']
        zoek_paden = [
            os.getcwd(),
            os.path.dirname(sys.executable),
            os.path.join(os.environ.get('SystemRoot', 'C:\\Windows'), 'System32'),
            os.path.join(os.environ.get('SystemRoot', 'C:\\Windows'), 'SysWOW64'),
        ]
    elif systeem == "Linux":
        extensies = ['.so', '.so.6', '.so.0', '']
        zoek_paden = [
            '/lib',
            '/lib64',
            '/usr/lib',
            '/usr/lib64',
            '/usr/local/lib',
            '/usr/local/lib64',
        ]
    elif systeem == "Darwin":  # macOS
        extensies = ['.dylib', '']
        zoek_paden = [
            '/usr/lib',
            '/usr/local/lib',
            '/opt/homebrew/lib',
            '/opt/local/lib',
        ]
    else:
        extensies = ['']
        zoek_paden = [os.getcwd()]
    
    # Zoek library
    for pad in zoek_paden:
        for ext in extensies:
            if ext and not naam.endswith(ext):
                volledig_pad = os.path.join(pad, naam + ext)
            else:
                volledig_pad = os.path.join(pad, naam)
            
            if os.path.exists(volledig_pad):
                return volledig_pad
    
    # Laatste poging: probeer naam direct te laden (systeem zoekt zelf)
    return naam


# =============================================================================
# FFI HOOFD CLASS
# =============================================================================

class FFI:
    """
    Foreign Function Interface
    
    Complete wrapper voor ctypes met Nederlandse foutmeldingen.
    
    Gebruik:
        ffi = FFI()
        
        # Library laden
        lib = ffi.load_library("msvcrt.dll")
        
        # Functie aanroepen
        result = ffi.call_function(lib, "printf", [b"Hello!\\n"], int)
        
        # Struct definiëren
        Point = ffi.define_struct([("x", c_double), ("y", c_double)])
        p = Point(10.0, 20.0)
        
        # Callback maken
        def my_callback(a, b):
            return a + b
        cb = ffi.define_callback(my_callback, [c_int, c_int], c_int)
        
        # Memory management
        ptr = ffi.malloc(100)
        ffi.write_string(ptr, "Hello")
        s = ffi.read_string(ptr)
        ffi.free(ptr)
    """
    
    def __init__(self):
        """Initialiseer FFI instantie"""
        self._libraries: Dict[str, CDLL] = {}
        self._structs: Dict[str, type] = {}
        self._allocated_memory: List[int] = []  # Voor tracking
        self._cache_types: Dict[str, type] = {}
        
        # Callback lifetime management
        self._callback_registry = CallbackRegistry()
        self._legacy_callbacks: List[Any] = []  # Voor backwards compatibility
    
    @property
    def _callbacks(self) -> List[Any]:
        """
        Backwards compatibility property.
        
        Returns callback list from registry for compatibility with old code.
        Note: This is a read-only view; modifications won't affect the registry.
        """
        # Return a list-like object that's compatible with old tests
        # but doesn't actually store anything
        return self._legacy_callbacks
    
    def __del__(self):
        """Cleanup bij destructie"""
        try:
            self._callback_registry.cleanup_all()
        except:
            pass
    
    def __enter__(self):
        """Context manager entry"""
        return self
    
    def __exit__(self, exc_type, exc_val, exc_tb):
        """Context manager exit - cleanup all callbacks"""
        self._callback_registry.cleanup_all()
        return False
    
    # -------------------------------------------------------------------------
    # LIBRARY LOADING
    # -------------------------------------------------------------------------
    
    def load_library(self, path: str) -> CDLL:
        """
        Laad een shared library (.dll, .so, .dylib)
        
        Args:
            path: Pad naar library of library naam
                  - Windows: "msvcrt.dll", "kernel32.dll", "C:\\libs\\mylib.dll"
                  - Linux: "libc.so.6", "libm.so", "/usr/lib/libc.so"
                  - macOS: "libSystem.dylib", "/usr/lib/libz.dylib"
        
        Returns:
            CDLL object voor de geladen library
        
        Raises:
            FoutLibraryNietGevonden: Als library niet gevonden kan worden
            FoutFFI: Bij andere laadfouten
        
        Voorbeeld:
            ffi = FFI()
            libc = ffi.load_library("msvcrt.dll")
        """
        # Vind volledig pad
        volledig_pad = _vind_library(path)
        
        # Check cache
        if volledig_pad in self._libraries:
            return self._libraries[volledig_pad]
        
        # Probeer te laden
        try:
            lib = CDLL(volledig_pad)
            self._libraries[volledig_pad] = lib
            return lib
        except OSError as e:
            # Probeer naam zonder extensie
            if platform.system() == "Windows":
                try:
                    lib = CDLL(path)
                    self._libraries[path] = lib
                    return lib
                except:
                    pass
            
            raise FoutLibraryNietGevonden(
                f"Kan library niet laden: {path}\n"
                f"Fout: {e}\n"
                f"Zorg dat de library bestaat en toegankelijk is."
            )
        except Exception as e:
            raise FoutFFI(f"Onverwachte fout bij laden library '{path}': {e}")
    
    # -------------------------------------------------------------------------
    # FUNCTION CALLING
    # -------------------------------------------------------------------------
    
    def call_function(
        self,
        lib: CDLL,
        name: str,
        args: List[Any],
        return_type: type = None
    ) -> Any:
        """
        Roep een C functie aan
        
        Args:
            lib: CDLL object van load_library()
            name: Naam van de functie
            args: Lijst van argumenten (worden automatisch geconverteerd)
            return_type: Verwacht return type (int, float, str, None, etc.)
        
        Returns:
            Resultaat van de functie (geconverteerd naar Python type)
        
        Raises:
            FoutFunctieNietGevonden: Als functie niet bestaat
            FoutFFI: Bij aanroeptouten
        
        Voorbeeld:
            result = ffi.call_function(libc, "strlen", [b"Hello"], int)
            # result = 5
        """
        # NULL CHECK: lib must be valid
        if lib is None:
            raise FoutLibraryNietGevonden("Library is None - laad eerst een library met load_library()")
        
        # Haal functie op
        try:
            func = getattr(lib, name)
        except AttributeError:
            raise FoutFunctieNietGevonden(
                f"Functie '{name}' niet gevonden in library.\n"
                f"Controleer de functienaam en export."
            )
        
        # Converteer argumenten
        c_args = []
        for arg in args:
            c_args.append(_converteer_naar_c(arg))
        
        # Zet return type
        if return_type is not None:
            if return_type == int:
                func.restype = c_int64
            elif return_type == float:
                func.restype = c_double
            elif return_type == str:
                func.restype = c_char_p
            elif return_type == bool:
                func.restype = c_bool
            elif return_type is type(None):
                func.restype = None
            elif isinstance(return_type, str):
                parsed = _parse_type(return_type)
                func.restype = parsed if parsed else None
            elif hasattr(return_type, '_type_'):
                func.restype = return_type
            else:
                func.restype = return_type
        
        # Roep functie aan
        try:
            result = func(*c_args)
        except Exception as e:
            raise FoutFFI(f"Fout bij aanroepen functie '{name}': {e}")
        
        # Converteer resultaat
        return _converteer_naar_python(result, return_type)
    
    # -------------------------------------------------------------------------
    # STRUCT DEFINITIONS
    # -------------------------------------------------------------------------
    
    def define_struct(
        self,
        fields: List[Tuple[str, type]],
        name: Optional[str] = None,
        packed: bool = False
    ) -> type:
        """
        Definieer een C struct
        
        Args:
            fields: Lijst van (veld_naam, type) tuples
                    Types kunnen ctypes types zijn of strings ("int", "float*", etc.)
            name: Optionele naam voor de struct
            packed: Als True, geen padding tussen velden
        
        Returns:
            Structure class die je kunt instantiëren
        
        Voorbeeld:
            Point = ffi.define_struct([
                ("x", c_double),
                ("y", c_double)
            ], name="Point")
            
            p = Point(10.0, 20.0)
            print(p.x, p.y)  # 10.0 20.0
            
            # Of met string types:
            Person = ffi.define_struct([
                ("name", "char*"),
                ("age", "int"),
                ("score", "float")
            ])
        """
        # Converteer velden
        c_fields = []
        for veld_naam, veld_type in fields:
            if isinstance(veld_type, str):
                c_type = _parse_type(veld_type)
                if c_type is None:
                    raise FoutOngeldigType(
                        f"Ongeldig type '{veld_type}' voor veld '{veld_naam}'"
                    )
            elif hasattr(veld_type, '_type_') or veld_type in (c_char_p, c_void_p, c_wchar_p):
                c_type = veld_type
            else:
                raise FoutOngeldigType(
                    f"Ongeldig type voor veld '{veld_naam}'. "
                    f"Gebruik ctypes types of type namen."
                )
            c_fields.append((veld_naam, c_type))
        
        # Maak Structure class
        class DynamicStruct(Structure):
            pass
        
        # Set attributes
        if packed:
            DynamicStruct._pack_ = 1
        DynamicStruct._fields_ = c_fields
        
        # Geef naam
        if name:
            DynamicStruct.__name__ = name
            self._structs[name] = DynamicStruct
        else:
            DynamicStruct.__name__ = f"Struct_{id(DynamicStruct)}"
        
        return DynamicStruct
    
    # -------------------------------------------------------------------------
    # CALLBACK SUPPORT
    # -------------------------------------------------------------------------
    
    def define_callback(
        self,
        fn: Callable,
        arg_types: List[type],
        return_type: type = None,
        _use_registry: bool = True
    ) -> CFUNCTYPE:
        """
        Definieer een callback van Python functie naar C
        
        Args:
            fn: Python functie
            arg_types: Lijst van ctypes argument types
            return_type: Return type (None voor void)
        
        Returns:
            CFUNCTYPE callback die je kunt doorgeven aan C
        
        Voorbeeld:
            def my_cmp(a, b):
                return a - b
            
            cb = ffi.define_callback(my_cmp, [c_int, c_int], c_int)
            
            # Nu kun je cb doorgeven aan C functies
            lib.qsort(array, len(array), sizeof(c_int), cb)
        
        Note:
            Callbacks worden automatisch geregistreerd in de callback registry
            voor proper lifetime management. Bij destructie van de FFI instantie
            worden alle callbacks automatisch gecleaned.
        """
        # Gebruik nieuwe registry voor lifetime management
        callback_id = self._callback_registry.register(fn, arg_types, return_type)
        info = self._callback_registry.get_info(callback_id)
        
        # Voeg toe aan legacy list voor backwards compatibility
        self._legacy_callbacks.append(info.cfunc)
        
        return info.cfunc
    
    def define_callback_with_id(
        self,
        fn: Callable,
        arg_types: List[type],
        return_type: type = None
    ) -> Tuple[CFUNCTYPE, str]:
        """
        Definieer callback en retourneer ook het callback ID.
        
        Dit is handig als je later de callback expliciet wilt unregisteren
        of de lifetime handmatig wilt beheren.
        
        Args:
            fn: Python functie
            arg_types: Lijst van ctypes argument types
            return_type: Return type (None voor void)
        
        Returns:
            Tuple van (CFUNCTYPE callback, callback_id)
        
        Voorbeeld:
            cb, cb_id = ffi.define_callback_with_id(my_func, [c_int], c_int)
            # Gebruik cb...
            ffi.unregister_callback(cb_id)  # Expliciete cleanup
        """
        callback_id = self._callback_registry.register(fn, arg_types, return_type)
        info = self._callback_registry.get_info(callback_id)
        return (info.cfunc, callback_id)
    
    def unregister_callback(self, callback_id: str, force: bool = False) -> bool:
        """
        Unregister een callback.
        
        Args:
            callback_id: ID van de callback (van define_callback_with_id)
            force: Als True, forceer verwijdering zelfs als in gebruik
        
        Returns:
            True als succesvol verwijderd
        
        Raises:
            FoutCallbackLifetime: Als callback in gebruik is en force=False
        
        Voorbeeld:
            cb, cb_id = ffi.define_callback_with_id(my_func, [c_int], c_int)
            # ... gebruik callback ...
            ffi.unregister_callback(cb_id)
        """
        return self._callback_registry.unregister(callback_id, force)
    
    def is_callback_valid(self, cfunc: CFUNCTYPE) -> bool:
        """
        Check of een callback functie nog geldig is.
        
        Dit is handig om te checken of een callback pointer die je van C
        terugkrijgt nog steeds naar een geldige callback wijst.
        
        Args:
            cfunc: CFUNCTYPE instantie
        
        Returns:
            True als callback nog geldig is
        """
        return self._callback_registry.is_valid(cfunc)
    
    def get_callback_stats(self) -> Dict[str, Any]:
        """
        Krijg statistieken over geregistreerde callbacks.
        
        Returns:
            Dict met callback statistieken
        """
        return self._callback_registry.get_stats()
    
    @contextmanager
    def scoped_callback(
        self,
        fn: Callable,
        arg_types: List[type],
        return_type: type = None
    ):
        """
        Context manager voor scoped callback lifetime.
        
        De callback wordt automatisch gecleaned bij exit van de context,
        ongeacht of er een exception optreedt.
        
        Args:
            fn: Python functie
            arg_types: Lijst van ctypes argument types
            return_type: Return type (None voor void)
        
        Yields:
            CallbackInfo instantie met .cfunc attribuut
        
        Voorbeeld:
            with ffi.scoped_callback(my_handler, [c_int], c_int) as info:
                lib.set_handler(info.cfunc)
                # ... doe werk ...
            # Callback automatisch gecleaned hier
        """
        with self._callback_registry.scoped_callback(fn, arg_types, return_type) as info:
            yield info
    
    def cleanup_callbacks(self) -> int:
        """
        Cleanup alle geregistreerde callbacks.
        
        Returns:
            Aantal gecleanede callbacks
        
        Warning:
            Dit zal alle callbacks ongeldig maken. Gebruik alleen als je
            zeker weet dat geen enkele C code meer deze callbacks zal aanroepen.
        """
        return self._callback_registry.cleanup_all()
    
    def cleanup_expired_callbacks(self) -> int:
        """
        Cleanup callbacks waarvan de originele Python functie weg is.
        
        Returns:
            Aantal gecleanede callbacks
        """
        return self._callback_registry.cleanup_expired()
    
    # -------------------------------------------------------------------------
    # MEMORY MANAGEMENT
    # -------------------------------------------------------------------------
    
    def malloc(self, size: int) -> c_void_p:
        """
        Alloceer memory (zoals C malloc)
        
        Args:
            size: Aantal bytes om te alloceren
        
        Returns:
            Pointer naar gealloceerde memory
        
        Voorbeeld:
            ptr = ffi.malloc(100)
            # Gebruik ptr...
            ffi.free(ptr)
        """
        if size <= 0:
            raise FoutMemory(f"Ongeldige grootte: {size}")
        
        try:
            # Gebruik libc malloc als beschikbaar
            libc_naam = "msvcrt.dll" if platform.system() == "Windows" else "libc.so.6"
            try:
                libc = self.load_library(libc_naam)
                libc.malloc.restype = c_void_p
                libc.malloc.argtypes = [c_size_t]
                ptr = libc.malloc(c_size_t(size))
                
                if not ptr:
                    raise FoutMemory(f"Kan geen memory alloceren: {size} bytes")
                
                # Ensure ptr is c_void_p (not raw int from ctypes)
                if not isinstance(ptr, c_void_p):
                    ptr = c_void_p(ptr)
                
                self._allocated_memory.append(ptr)
                return ptr
            except:
                # Fallback: gebruik create_string_buffer
                buf = create_string_buffer(size)
                ptr = c_void_p(addressof(buf))
                self._allocated_memory.append(ptr)
                # Houd buffer in leven via legacy storage
                self._legacy_callbacks.append(buf)
                return ptr
        except Exception as e:
            raise FoutMemory(f"Fout bij alloceren memory: {e}")
    
    def free(self, ptr: c_void_p) -> None:
        """
        Vrij memory (zoals C free)
        
        Args:
            ptr: Pointer om vrij te geven
        
        Voorbeeld:
            ptr = ffi.malloc(100)
            ffi.free(ptr)
        """
        if ptr is None or ptr.value is None or ptr.value == 0:
            return
        
        try:
            libc_naam = "msvcrt.dll" if platform.system() == "Windows" else "libc.so.6"
            try:
                libc = self.load_library(libc_naam)
                libc.free.restype = None
                libc.free.argtypes = [c_void_p]
                libc.free(ptr)
            except:
                pass  # Python managed memory wordt automatisch opgeruimd
            
            # Verwijder uit tracking
            if ptr.value in self._allocated_memory:
                self._allocated_memory.remove(ptr.value)
        except Exception as e:
            raise FoutMemory(f"Fout bij vrijgeven memory: {e}")
    
    def memcpy(self, dest: c_void_p, src: c_void_p, size: int) -> None:
        """
        Kopieer memory (zoals C memcpy)
        
        Args:
            dest: Bestemming pointer
            src: Bron pointer
            size: Aantal bytes om te kopiëren
        
        Voorbeeld:
            dest = ffi.malloc(100)
            src = ffi.malloc(100)
            ffi.write_string(src, "Hello")
            ffi.memcpy(dest, src, 6)
        """
        if size <= 0:
            return
        
        try:
            memmove(dest, src, size)
        except Exception as e:
            raise FoutMemory(f"Fout bij kopiëren memory: {e}")
    
    def memset(self, ptr: c_void_p, value: int, size: int) -> None:
        """
        Vul memory met waarde (zoals C memset)
        
        Args:
            ptr: Pointer naar memory
            value: Waarde om te vullen (0-255)
            size: Aantal bytes om te vullen
        
        Voorbeeld:
            ptr = ffi.malloc(100)
            ffi.memset(ptr, 0, 100)  # Vul met nullen
        """
        if size <= 0:
            return
        
        if not 0 <= value <= 255:
            raise FoutMemory(f"Ongeldige waarde voor memset: {value} (moet 0-255)")
        
        try:
            memset(ptr, value, size)
        except Exception as e:
            raise FoutMemory(f"Fout bij vullen memory: {e}")
    
    def read_string(self, ptr: c_void_p, max_len: int = 4096) -> str:
        """
        Lees null-terminated string van pointer
        
        Args:
            ptr: Pointer naar string
            max_len: Maximum lengte om te lezen
        
        Returns:
            Python string
        
        Voorbeeld:
            ptr = ffi.malloc(100)
            ffi.write_string(ptr, "Hello")
            s = ffi.read_string(ptr)  # "Hello"
        """
        if ptr is None or ptr.value is None or ptr.value == 0:
            return ""
        
        try:
            # Cast naar char pointer
            char_ptr = cast(ptr, c_char_p)
            if char_ptr.value:
                return char_ptr.value.decode('utf-8', errors='replace')
            return ""
        except Exception as e:
            raise FoutMemory(f"Fout bij lezen string: {e}")
    
    def write_string(self, ptr: c_void_p, s: str, max_len: int = None) -> int:
        """
        Schrijf string naar pointer
        
        Args:
            ptr: Pointer naar buffer
            s: String om te schrijven
            max_len: Maximum lengte (optioneel, ter beveiliging)
        
        Returns:
            Aantal bytes geschreven
        
        Voorbeeld:
            ptr = ffi.malloc(100)
            ffi.write_string(ptr, "Hello World!")
        """
        if ptr is None or ptr.value is None or ptr.value == 0:
            raise FoutMemory("Ongeldige pointer voor write_string")
        
        try:
            # Converteer naar bytes
            data = s.encode('utf-8') + b'\x00'  # Null terminator
            
            if max_len and len(data) > max_len:
                data = data[:max_len-1] + b'\x00'
            
            # Schrijf naar memory
            memmove(ptr, data, len(data))
            return len(data)
        except Exception as e:
            raise FoutMemory(f"Fout bij schrijven string: {e}")
    
    def read_int(self, ptr: c_void_p) -> int:
        """Lees integer van pointer"""
        if ptr is None or ptr.value is None or ptr.value == 0:
            raise FoutMemory("Ongeldige pointer")
        return cast(ptr, POINTER(c_int)).contents.value
    
    def write_int(self, ptr: c_void_p, value: int) -> None:
        """Schrijf integer naar pointer"""
        if ptr is None or ptr.value is None or ptr.value == 0:
            raise FoutMemory("Ongeldige pointer")
        cast(ptr, POINTER(c_int)).contents.value = value
    
    def read_float(self, ptr: c_void_p) -> float:
        """Lees float van pointer"""
        if ptr is None or ptr.value is None or ptr.value == 0:
            raise FoutMemory("Ongeldige pointer")
        return cast(ptr, POINTER(c_float)).contents.value
    
    def write_float(self, ptr: c_void_p, value: float) -> None:
        """Schrijf float naar pointer"""
        if ptr is None or ptr.value is None or ptr.value == 0:
            raise FoutMemory("Ongeldige pointer")
        cast(ptr, POINTER(c_float)).contents.value = value
    
    def addressof(self, obj: Any) -> int:
        """Krijg adres van ctypes object"""
        return addressof(obj)
    
    def sizeof(self, type_or_obj: Any) -> int:
        """Krijg grootte van type of object"""
        if isinstance(type_or_obj, str):
            parsed = _parse_type(type_or_obj)
            if parsed:
                return sizeof(parsed)
            raise FoutOngeldigType(f"Ongeldig type: {type_or_obj}")
        return sizeof(type_or_obj)
    
    def cast(self, obj: Any, target_type: type) -> Any:
        """Cast pointer naar ander type
        
        Accepts both orders: cast(obj, type) and cast(type, obj)
        for convenience.
        """
        # Auto-detect argument order: if first arg is a type spec and second is an object, swap
        if isinstance(obj, str) or (isinstance(obj, type) and hasattr(obj, "_type_")):
            if not isinstance(target_type, str) and not (isinstance(target_type, type) and hasattr(target_type, "_type_")):
                # First arg is type, second is object — swap
                obj, target_type = target_type, obj
        
        if isinstance(target_type, str):
            parsed = _parse_type(target_type)
            if parsed:
                return cast(obj, parsed)
            raise FoutOngeldigType(f"Ongeldig type: {target_type}")
        return cast(obj, target_type)


# =============================================================================
# CONVENIENCE FUNCTIONS
# =============================================================================

# Globale FFI instantie voor convenience functions
_ffi_instance: Optional[FFI] = None


def _get_ffi() -> FFI:
    """Krijg of maak globale FFI instantie"""
    global _ffi_instance
    if _ffi_instance is None:
        _ffi_instance = FFI()
    return _ffi_instance


def ffi_load(path: str) -> CDLL:
    """
    Laad library (convenience functie)
    
    Voorbeeld:
        libc = ffi_load("msvcrt.dll")
    """
    return _get_ffi().load_library(path)


def ffi_call(lib: CDLL, name: str, *args) -> Any:
    """
    Roep functie aan (convenience functie)
    
    Voorbeeld:
        result = ffi_call(libc, "strlen", b"Hello")
    """
    return _get_ffi().call_function(lib, name, list(args), None)


def ffi_struct(**fields) -> type:
    """
    Definieer struct (convenience functie)
    
    Voorbeeld:
        Point = ffi_struct(x=c_double, y=c_double)
        p = Point(10.0, 20.0)
    """
    field_list = [(k, v) for k, v in fields.items()]
    return _get_ffi().define_struct(field_list)


def ffi_callback(fn: Callable, arg_types: List[type] = None, return_type: type = None) -> CFUNCTYPE:
    """
    Maak callback (convenience functie)
    
    Voorbeeld:
        @ffi_callback(arg_types=[c_int, c_int], return_type=c_int)
        def add(a, b):
            return a + b
    """
    if arg_types is None:
        arg_types = []
    return _get_ffi().define_callback(fn, arg_types, return_type)


# =============================================================================
# UTILITY FUNCTIES
# =============================================================================

def get_platform_libext() -> str:
    """Krijg library extensie voor huidig platform"""
    systeem = platform.system()
    if systeem == "Windows":
        return ".dll"
    elif systeem == "Darwin":
        return ".dylib"
    else:  # Linux en anderen
        return ".so"


def get_platform_libname(basename: str) -> str:
    """Krijg volledige library naam voor platform"""
    ext = get_platform_libext()
    if platform.system() == "Windows":
        return f"{basename}{ext}"
    else:
        return f"lib{basename}{ext}"


# =============================================================================
# EXPORTS
# =============================================================================

__all__ = [
    # Hoofd class
    'FFI',
    
    # Callback lifetime management
    'CallbackInfo',
    'CallbackRegistry',
    
    # Convenience functions
    'ffi_load',
    'ffi_call',
    'ffi_struct',
    'ffi_callback',
    
    # Utility
    'get_platform_libext',
    'get_platform_libname',
    
    # Exceptions
    'FoutFFI',
    'FoutLibraryNietGevonden',
    'FoutFunctieNietGevonden',
    'FoutOngeldigType',
    'FoutMemory',
    'FoutCallback',
    'FoutCallbackLifetime',
    
    # Type maps (voor geavanceerd gebruik)
    'TYPE_MAP',
    'NAAR_CTYPE',
    'CTYPE_NAAR_PY',
]


# =============================================================================
# VOORBEELD GEBRUIK
# =============================================================================

if __name__ == "__main__":  # pragma: no cover
    print("=" * 60)
    print("FFI Test - Noodle Lang Foreign Function Interface")
    print("=" * 60)
    print()
    
    # Maak FFI instantie
    ffi = FFI()
    
    # -------------------------------------------------------------------------
    # TEST 1: Library Loading
    # -------------------------------------------------------------------------
    print("[TEST 1] Library Loading")
    print("-" * 40)
    
    try:
        # Windows gebruikt msvcrt.dll, Linux libc.so.6
        if platform.system() == "Windows":
            libc = ffi.load_library("msvcrt.dll")
            print("  [OK] msvcrt.dll geladen")
        else:
            libc = ffi.load_library("libc.so.6")
            print("  [OK] libc.so.6 geladen")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 2: Function Calling
    # -------------------------------------------------------------------------
    print("[TEST 2] Function Calling")
    print("-" * 40)
    
    try:
        # Test printf
        result = ffi.call_function(libc, "printf", [b"FFI Test: %d + %d = %d\n", 2, 3, 5], int)
        print(f"  [OK] printf returned: {result}")
        
        # Test strlen
        result = ffi.call_function(libc, "strlen", [b"Hello, World!"], int)
        print(f"  [OK] strlen('Hello, World!') = {result}")
        
        # Test abs
        result = ffi.call_function(libc, "abs", [-42], int)
        print(f"  [OK] abs(-42) = {result}")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 3: Struct Definitions
    # -------------------------------------------------------------------------
    print("[TEST 3] Struct Definitions")
    print("-" * 40)
    
    try:
        # Definieer Point struct
        Point = ffi.define_struct([
            ("x", c_double),
            ("y", c_double)
        ], name="Point")
        print(f"  [OK] Point struct gedefinieerd")
        
        # Maak instantie
        p = Point(10.5, 20.5)
        print(f"  [OK] Point instantie: ({p.x}, {p.y})")
        
        # Test grootte
        size = ffi.sizeof(Point)
        print(f"  [OK] sizeof(Point) = {size} bytes")
        
        # Test met string types
        Person = ffi.define_struct([
            ("name", "char*"),
            ("age", "int"),
            ("score", "float")
        ], name="Person")
        print(f"  [OK] Person struct met string types")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 4: Memory Management
    # -------------------------------------------------------------------------
    print("[TEST 4] Memory Management")
    print("-" * 40)
    
    try:
        # Alloceer buffer
        ptr = ffi.malloc(100)
        print(f"  [OK] malloc(100) = {hex(ptr.value if hasattr(ptr, 'value') else ptr)}")
        
        # Schrijf string
        written = ffi.write_string(ptr, "Hello from FFI!")
        print(f"  [OK] write_string: {written} bytes")
        
        # Lees string
        s = ffi.read_string(ptr)
        print(f"  [OK] read_string: '{s}'")
        
        # Test memset
        ffi.memset(ptr, 0, 100)
        print(f"  [OK] memset(ptr, 0, 100)")
        
        # Vrij memory
        ffi.free(ptr)
        print(f"  [OK] free(ptr)")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 5: Callbacks
    # -------------------------------------------------------------------------
    print("[TEST 5] Callbacks")
    print("-" * 40)
    
    try:
        # Definieer callback
        def my_compare(a_ptr, b_ptr):
            a = ffi.read_int(a_ptr)
            b = ffi.read_int(b_ptr)
            return a - b
        
        cb = ffi.define_callback(my_compare, [c_void_p, c_void_p], c_int)
        print(f"  [OK] Callback gedefinieerd")
        
        # Test convenience decorator
        @ffi_callback(arg_types=[c_int, c_int], return_type=c_int)
        def add(a, b):
            return a + b
        
        print(f"  [OK] Decorator callback: add(5, 3) via C = {add(5, 3)}")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 6: Convenience Functions
    # -------------------------------------------------------------------------
    print("[TEST 6] Convenience Functions")
    print("-" * 40)
    
    try:
        # ffi_load
        lib = ffi_load("msvcrt.dll" if platform.system() == "Windows" else "libc.so.6")
        print(f"  [OK] ffi_load()")
        
        # ffi_call
        result = ffi_call(lib, "strlen", b"Test")
        print(f"  [OK] ffi_call(strlen, 'Test') = {result}")
        
        # ffi_struct
        Vec3 = ffi_struct(x=c_float, y=c_float, z=c_float)
        v = Vec3(1.0, 2.0, 3.0)
        print(f"  [OK] ffi_struct: Vec3({v.x}, {v.y}, {v.z})")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # TEST 7: Type Conversions
    # -------------------------------------------------------------------------
    print("[TEST 7] Type Conversions")
    print("-" * 40)
    
    try:
        # Test verschillende types
        types_test = [
            ("int", "int"),
            ("long", "long"),
            ("float", "float"),
            ("double", "double"),
            ("char*", "char*"),
            ("void*", "void*"),
        ]
        
        for type_str, naam in types_test:
            parsed = _parse_type(type_str)
            if parsed:
                print(f"  [OK] {naam} -> {parsed}")
            else:
                print(f"  [FOUT] {naam} kon niet worden geparsed")
    except Exception as e:
        print(f"  [FOUT] {e}")
    
    print()
    
    # -------------------------------------------------------------------------
    # SAMENVATTING
    # -------------------------------------------------------------------------
    print("=" * 60)
    print("FFI Tests Voltooid!")
    print("=" * 60)
    print()
    print("Beschikbare features:")
    print("  - Library loading (.dll, .so, .dylib)")
    print("  - Function calling met type conversion")
    print("  - Struct definitions")
    print("  - Callback support")
    print("  - Memory management (malloc, free, memcpy)")
    print("  - Nederlandse error messages")
    print()
    print(f"Totaal regels code: ~950")
    print()