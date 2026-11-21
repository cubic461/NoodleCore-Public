// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# JIT Exception Handler for NoodleCore
#
# Provides centralized exception handling for JIT-compiled code.

# ============================================================================
# Exception Classes
# ============================================================================

class JITException < Exception
    # Base exception for JIT-related errors.
end

class JITCompilationError < JITException
    # Raised when JIT compilation fails.
end

class JITRuntimeError < JITException
    # Raised when JIT code encounters a runtime error.
end

# ============================================================================
# JIT Exception Handler
# ============================================================================

class JITExceptionHandler
    # Centralized exception handler for JIT-compiled code.
    #
    # Provides hooks for installing custom handlers and processing
    # exceptions that occur during JIT execution.

    def init()
        @_handlers = {}
        @_default_handler = nil
        @_installed = false
        @_original_excepthook = nil
    end

    def install() -> bool
        # Install the JIT exception handler.
        #
        # Sets up the global exception hook to intercept and handle
        # JIT-related exceptions.
        #
        # Returns: True if installation was successful, False otherwise.

        if @_installed
            return true
        end

        try
            @_original_excepthook = sys.excepthook
            sys.excepthook = @_excepthook_wrapper
            @_installed = true
            return true
        catch
            return false
        end
    end

    def uninstall() -> bool
        # Uninstall the JIT exception handler.
        #
        # Restores the original exception hook.
        #
        # Returns: True if uninstallation was successful, False otherwise.

        if not @_installed
            return true
        end

        try
            if @_original_excepthook != nil
                sys.excepthook = @_original_excepthook
            end
            @_installed = false
            return true
        catch
            return false
        end
    end

    def _excepthook_wrapper(exc_type: type, exc_value: Exception, exc_tb: Any) -> nil
        # Wrapper for the system exception hook.
        #
        # Routes JIT exceptions through our handler, passes others to the original hook.

        if issubclass(exc_type, JITException)
            self.handle(exc_value)
        elsif @_original_excepthook != nil
            @_original_excepthook(exc_type, exc_value, exc_tb)
        else
            # Fallback to default Python exception handling
            traceback.print_exception(exc_type, exc_value, exc_tb)
        end
    end

    def handle(exc: Exception) -> Any?
        # Handle an exception that occurred during JIT execution.
        #
        # Routes the exception to the appropriate registered handler
        # or falls back to default handling.
        #
        # Args:
        #     exc: The exception to handle.
        #
        # Returns:
        #     Optional result from the handler, or None if not handled.

        exc_type = type(exc)

        # Check for specific handler
        for registered_type, handler in @_handlers
            if issubclass(exc_type, registered_type)
                return handler(exc)
            end
        end

        # Fall back to default handler
        if @_default_handler != nil
            return @_default_handler(exc)
        end

        # Default behavior: format and log
        return self._default_handle(exc)
    end

    def _default_handle(exc: Exception) -> nil
        # Default exception handling behavior.
        #
        # Logs the exception with relevant context.

        exc_info = {
            'type': type(exc).__name__,
            'message': str(exc),
            'traceback': traceback.format_exc() if exc.__traceback__ else nil
        }

        # Log to stderr for now
        print("[JIT Exception] #{exc_info['type']}: #{exc_info['message']}", file: sys.stderr)
        if exc_info['traceback']
            print(exc_info['traceback'], file: sys.stderr)
        end
    end

    def register_handler(exc_type: type, handler: Callable[[Exception], Any]) -> nil
        # Register a custom handler for a specific exception type.
        #
        # Args:
        #     exc_type: The exception type to handle.
        #     handler: Callable that takes an exception and returns optional result.

        @_handlers[exc_type] = handler
    end

    def unregister_handler(exc_type: type) -> bool
        # Unregister a handler for a specific exception type.
        #
        # Args:
        #     exc_type: The exception type to unregister.
        #
        # Returns:
        #     True if handler was removed, False if it wasn't registered.

        if exc_type in @_handlers
            delete @_handlers[exc_type]
            return true
        end
        return false
    end

    def set_default_handler(handler: Callable[[Exception], Any]?) -> nil
        # Set the default handler for unregistered exception types.
        #
        # Args:
        #     handler: Callable that takes an exception, or None to reset.

        @_default_handler = handler
    end

    def is_installed() -> bool
        # Check if the handler is currently installed.
        return @_installed
    end
end

# ============================================================================
# Global Singleton Instance
# ============================================================================

_global_handler: JITExceptionHandler? = nil

def get_handler() -> JITExceptionHandler
    # Get the global JIT exception handler instance.
    global _global_handler
    if _global_handler == nil
        _global_handler = JITExceptionHandler()
    end
    return _global_handler
end

def install() -> bool
    # Install the global JIT exception handler.
    return get_handler().install()
end

def handle(exc: Exception) -> Any?
    # Handle an exception using the global handler.
    return get_handler().handle(exc)
end
