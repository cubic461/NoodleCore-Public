"""
Configuration Module for NoodleLang
Provides configuration file management with support for multiple formats

Features:
- config.load(file) - Load configuration from file (JSON, YAML, INI, TOML)
- config.get(key, default) - Get configuration value with dot notation
- config.set(key, value) - Set configuration value with dot notation
- config.save(file) - Save configuration to file
- config.has(key) - Check if configuration key exists
- config.delete(key) - Delete configuration key
- config.clear() - Clear all configuration values
- config.reload() - Reload configuration from last loaded file
- config.all() - Get all configuration values
"""

import json
import os
from typing import Any, Dict, Optional, Union, List
from pathlib import Path


class Config:
    """
    Configuration manager for NoodleLang.
    
    Manages configuration with support for:
    - Multiple file formats (JSON, YAML, INI, TOML)
    - Dot notation for nested keys (e.g., "database.host")
    - Default values
    - Auto-save option
    - Type preservation
    """
    
    def __init__(self, auto_save: bool = False):
        """
        Initialize configuration manager.
        
        Args:
            auto_save: Automatically save changes to file (default: False)
        """
        self._config: Dict[str, Any] = {}
        self._file_path: Optional[Path] = None
        self._auto_save = auto_save
        self._format: Optional[str] = None
    
    def load(self, file_path: Union[str, Path]) -> 'Config':
        """
        Load configuration from file.
        
        Supports formats: JSON (.json), YAML (.yaml, .yml), INI (.ini), TOML (.toml)
        
        Args:
            file_path: Path to configuration file
            
        Returns:
            Self for method chaining
            
        Raises:
            FileNotFoundError: If file doesn't exist
            ValueError: If file format is not supported
        """
        path = Path(file_path)
        
        if not path.exists():
            raise FileNotFoundError(f"Configuration file not found: {file_path}")
        
        self._file_path = path
        self._format = path.suffix.lower()
        
        content = path.read_text(encoding='utf-8')
        
        if self._format == '.json':
            self._config = self._parse_json(content)
        elif self._format in ('.yaml', '.yml'):
            self._config = self._parse_yaml(content)
        elif self._format == '.ini':
            self._config = self._parse_ini(content)
        elif self._format == '.toml':
            self._config = self._parse_toml(content)
        else:
            raise ValueError(f"Unsupported configuration format: {self._format}")
        
        return self
    
    def _parse_json(self, content: str) -> Dict[str, Any]:
        """Parse JSON content."""
        return json.loads(content)
    
    def _parse_yaml(self, content: str) -> Dict[str, Any]:
        """Parse YAML content. Falls back to basic parsing if PyYAML not installed."""
        try:
            import yaml
            return yaml.safe_load(content) or {}
        except ImportError:
            # Basic YAML-like parsing for simple configs
            return self._parse_simple_yaml(content)
    
    def _parse_simple_yaml(self, content: str) -> Dict[str, Any]:
        """
        Basic YAML parser for simple key-value configs.
        Handles: key: value, nested via indentation
        """
        result: Dict[str, Any] = {}
        lines = content.split('\n')
        current_path: List[str] = []
        
        for line in lines:
            # Skip empty lines and comments
            stripped = line.lstrip()
            if not stripped or stripped.startswith('#'):
                continue
            
            # Calculate indentation level
            indent = len(line) - len(stripped)
            level = indent // 2
            
            # Adjust current path based on indentation
            if level < len(current_path):
                current_path = current_path[:level]
            
            # Parse key: value
            if ':' in stripped:
                key, _, value = stripped.partition(':')
                key = key.strip()
                value = value.strip()
                
                # Convert value types
                if value:
                    parsed_value = self._convert_value(value)
                    self._set_nested(result, current_path + [key], parsed_value)
                else:
                    # Nested key without value
                    current_path.append(key)
                    self._set_nested(result, current_path, {})
        
        return result
    
    def _parse_ini(self, content: str) -> Dict[str, Any]:
        """Parse INI content into nested dict."""
        result: Dict[str, Any] = {}
        current_section = None
        
        for line in content.split('\n'):
            line = line.strip()
            
            # Skip empty lines and comments
            if not line or line.startswith('#') or line.startswith(';'):
                continue
            
            # Section header
            if line.startswith('[') and line.endswith(']'):
                current_section = line[1:-1]
                result[current_section] = {}
                continue
            
            # Key = value
            if '=' in line:
                key, _, value = line.partition('=')
                key = key.strip()
                value = value.strip()
                
                parsed_value = self._convert_value(value)
                
                if current_section:
                    result[current_section][key] = parsed_value
                else:
                    result[key] = parsed_value
        
        return result
    
    def _parse_toml(self, content: str) -> Dict[str, Any]:
        """Parse TOML content. Falls back to basic parsing if tomli not installed."""
        try:
            # Try tomllib (Python 3.11+) or tomli
            try:
                import tomllib
            except ImportError:
                import tomli as tomllib
            
            import io
            return tomllib.loads(content)
        except ImportError:
            # Basic TOML-like parsing
            return self._parse_simple_toml(content)
    
    def _parse_simple_toml(self, content: str) -> Dict[str, Any]:
        """
        Basic TOML parser for simple configs.
        Handles: key = value, [sections], basic strings/numbers/bools
        """
        result: Dict[str, Any] = {}
        current_section = None
        
        for line in content.split('\n'):
            line = line.strip()
            
            # Skip empty lines and comments
            if not line or line.startswith('#'):
                continue
            
            # Section header
            if line.startswith('[') and line.endswith(']'):
                current_section = line[1:-1]
                # Handle nested sections like [database.connection]
                if '.' in current_section:
                    parts = current_section.split('.')
                    self._ensure_nested(result, parts)
                else:
                    if current_section not in result:
                        result[current_section] = {}
                continue
            
            # Key = value
            if '=' in line:
                key, _, value = line.partition('=')
                key = key.strip()
                value = value.strip()
                
                # Parse TOML value
                parsed_value = self._parse_toml_value(value)
                
                if current_section:
                    if '.' in current_section:
                        parts = current_section.split('.')
                        target = self._get_nested(result, parts[:-1])
                        if parts[-1] not in target:
                            target[parts[-1]] = {}
                        target[parts[-1]][key] = parsed_value
                    else:
                        result[current_section][key] = parsed_value
                else:
                    result[key] = parsed_value
        
        return result
    
    def _parse_toml_value(self, value: str) -> Any:
        """Parse a TOML value."""
        # String
        if (value.startswith('"') and value.endswith('"')) or \
           (value.startswith("'") and value.endswith("'")):
            return value[1:-1]
        
        # Boolean
        if value.lower() == 'true':
            return True
        if value.lower() == 'false':
            return False
        
        # Array (basic)
        if value.startswith('[') and value.endswith(']'):
            try:
                return json.loads(value)
            except:
                return value
        
        # Number
        try:
            if '.' in value:
                return float(value)
            return int(value)
        except ValueError:
            return value
    
    def _convert_value(self, value: str) -> Any:
        """Convert string value to appropriate type."""
        # Remove quotes
        if (value.startswith('"') and value.endswith('"')) or \
           (value.startswith("'") and value.endswith("'")):
            return value[1:-1]
        
        # Boolean
        lower = value.lower()
        if lower in ('true', 'yes', 'on', '1'):
            return True
        if lower in ('false', 'no', 'off', '0'):
            return False
        
        # None
        if lower in ('null', 'none', '~'):
            return None
        
        # Number
        try:
            if '.' in value:
                return float(value)
            return int(value)
        except ValueError:
            pass
        
        return value
    
    def get(self, key: str, default: Any = None) -> Any:
        """
        Get configuration value using dot notation.
        
        Args:
            key: Configuration key (supports dot notation: "database.host")
            default: Default value if key doesn't exist
            
        Returns:
            Configuration value or default
            
        Examples:
            config.get("database.host")  # Returns nested value
            config.get("port", 8080)     # Returns 8080 if not set
        """
        keys = key.split('.')
        value = self._config
        
        for k in keys:
            if isinstance(value, dict) and k in value:
                value = value[k]
            else:
                return default
        
        return value
    
    def set(self, key: str, value: Any) -> 'Config':
        """
        Set configuration value using dot notation.
        
        Args:
            key: Configuration key (supports dot notation: "database.host")
            value: Value to set
            
        Returns:
            Self for method chaining
            
        Examples:
            config.set("database.host", "localhost")
            config.set("database.port", 5432)
        """
        keys = key.split('.')
        self._set_nested(self._config, keys, value)
        
        if self._auto_save and self._file_path:
            self.save(self._file_path)
        
        return self
    
    def _set_nested(self, data: Dict[str, Any], keys: List[str], value: Any) -> None:
        """Set nested dictionary value."""
        for key in keys[:-1]:
            if key not in data:
                data[key] = {}
            elif not isinstance(data[key], dict):
                data[key] = {}
            data = data[key]
        
        if keys:
            data[keys[-1]] = value
    
    def _get_nested(self, data: Dict[str, Any], keys: List[str]) -> Dict[str, Any]:
        """Get nested dictionary."""
        for key in keys:
            if key in data and isinstance(data[key], dict):
                data = data[key]
            else:
                return {}
        return data
    
    def _ensure_nested(self, data: Dict[str, Any], keys: List[str]) -> None:
        """Ensure nested path exists."""
        for key in keys:
            if key not in data:
                data[key] = {}
            data = data[key]
    
    def has(self, key: str) -> bool:
        """
        Check if configuration key exists.
        
        Args:
            key: Configuration key (supports dot notation)
            
        Returns:
            True if key exists, False otherwise
        """
        keys = key.split('.')
        value = self._config
        
        for k in keys:
            if isinstance(value, dict) and k in value:
                value = value[k]
            else:
                return False
        
        return True
    
    def delete(self, key: str) -> bool:
        """
        Delete configuration key.
        
        Args:
            key: Configuration key (supports dot notation)
            
        Returns:
            True if key was deleted, False if it didn't exist
        """
        keys = key.split('.')
        
        if not keys:
            return False
        
        data = self._config
        for k in keys[:-1]:
            if isinstance(data, dict) and k in data:
                data = data[k]
            else:
                return False
        
        if isinstance(data, dict) and keys[-1] in data:
            del data[keys[-1]]
            
            if self._auto_save and self._file_path:
                self.save(self._file_path)
            
            return True
        
        return False
    
    def clear(self) -> 'Config':
        """
        Clear all configuration values.
        
        Returns:
            Self for method chaining
        """
        self._config = {}
        
        if self._auto_save and self._file_path:
            self.save(self._file_path)
        
        return self
    
    def save(self, file_path: Optional[Union[str, Path]] = None) -> 'Config':
        """
        Save configuration to file.
        
        Args:
            file_path: Path to save to (uses loaded file path if not specified)
            
        Returns:
            Self for method chaining
            
        Raises:
            ValueError: If no file path specified and none was loaded
        """
        if file_path is None and self._file_path is None:
            raise ValueError("No file path specified and none was loaded")
        
        path = Path(file_path) if file_path else self._file_path
        if path is None:
            raise ValueError("No file path available")
        
        # Determine format from extension
        suffix = path.suffix.lower()
        
        if suffix == '.json':
            content = self._serialize_json()
        elif suffix in ('.yaml', '.yml'):
            content = self._serialize_yaml()
        elif suffix == '.ini':
            content = self._serialize_ini()
        elif suffix == '.toml':
            content = self._serialize_toml()
        else:
            # Default to JSON
            content = self._serialize_json()
        
        # Ensure parent directory exists
        path.parent.mkdir(parents=True, exist_ok=True)
        
        path.write_text(content, encoding='utf-8')
        
        if file_path:
            self._file_path = path
            self._format = suffix
        
        return self
    
    def _serialize_json(self) -> str:
        """Serialize config to JSON."""
        return json.dumps(self._config, indent=2, ensure_ascii=False)
    
    def _serialize_yaml(self) -> str:
        """Serialize config to YAML."""
        try:
            import yaml
            return yaml.dump(self._config, default_flow_style=False, allow_unicode=True)
        except ImportError:
            # Basic YAML serialization
            return self._serialize_simple_yaml(self._config, 0)
    
    def _serialize_simple_yaml(self, data: Dict[str, Any], indent: int) -> str:
        """Basic YAML serialization."""
        lines = []
        prefix = '  ' * indent
        
        for key, value in data.items():
            if isinstance(value, dict):
                lines.append(f"{prefix}{key}:")
                lines.append(self._serialize_simple_yaml(value, indent + 1))
            elif isinstance(value, list):
                lines.append(f"{prefix}{key}:")
                for item in value:
                    if isinstance(item, dict):
                        lines.append(f"{prefix}  -")
                        lines.append(self._serialize_simple_yaml(item, indent + 2))
                    else:
                        lines.append(f"{prefix}  - {self._format_yaml_value(item)}")
            else:
                lines.append(f"{prefix}{key}: {self._format_yaml_value(value)}")
        
        return '\n'.join(lines)
    
    def _format_yaml_value(self, value: Any) -> str:
        """Format a value for YAML output."""
        if isinstance(value, bool):
            return 'true' if value else 'false'
        if value is None:
            return 'null'
        if isinstance(value, str):
            # Quote strings if they contain special characters
            if any(c in value for c in ':#[]{}|>'):
                return f'"{value}"'
            return value
        return str(value)
    
    def _serialize_ini(self) -> str:
        """Serialize config to INI format."""
        lines = []
        root_items = {}
        
        # Separate root items from sections
        for key, value in self._config.items():
            if isinstance(value, dict):
                # Write section
                lines.append(f"[{key}]")
                for sub_key, sub_value in value.items():
                    lines.append(f"{sub_key} = {self._format_ini_value(sub_value)}")
                lines.append('')
            else:
                root_items[key] = value
        
        # Write root items first if any
        if root_items:
            root_lines = []
            for key, value in root_items.items():
                root_lines.append(f"{key} = {self._format_ini_value(value)}")
            lines = root_lines + lines
        
        return '\n'.join(lines)
    
    def _format_ini_value(self, value: Any) -> str:
        """Format a value for INI output."""
        if isinstance(value, bool):
            return 'true' if value else 'false'
        if value is None:
            return 'null'
        if isinstance(value, str):
            # Quote strings if they contain spaces
            if ' ' in value or '=' in value:
                return f'"{value}"'
            return value
        return str(value)
    
    def _serialize_toml(self) -> str:
        """Serialize config to TOML format."""
        lines = []
        tables = []
        
        # Root-level key-value pairs first
        for key, value in self._config.items():
            if isinstance(value, dict):
                tables.append((key, value))
            else:
                lines.append(f"{key} = {self._format_toml_value(value)}")
        
        # Then tables (sections)
        for name, data in tables:
            lines.append('')
            lines.append(f"[{name}]")
            for key, value in data.items():
                if isinstance(value, dict):
                    # Nested table
                    lines.append('')
                    lines.append(f"[{name}.{key}]")
                    for k, v in value.items():
                        lines.append(f"{k} = {self._format_toml_value(v)}")
                else:
                    lines.append(f"{key} = {self._format_toml_value(value)}")
        
        return '\n'.join(lines)
    
    def _format_toml_value(self, value: Any) -> str:
        """Format a value for TOML output."""
        if isinstance(value, bool):
            return 'true' if value else 'false'
        if value is None:
            return '""'  # TOML doesn't have null
        if isinstance(value, str):
            return f'"{value}"'
        if isinstance(value, list):
            serialized = ', '.join(self._format_toml_value(v) for v in value)
            return f'[{serialized}]'
        return str(value)
    
    def reload(self) -> 'Config':
        """
        Reload configuration from last loaded file.
        
        Returns:
            Self for method chaining
            
        Raises:
            ValueError: If no file was previously loaded
        """
        if self._file_path is None:
            raise ValueError("No file was previously loaded")
        
        return self.load(self._file_path)
    
    def all(self) -> Dict[str, Any]:
        """
        Get all configuration values.
        
        Returns:
            Copy of all configuration values
        """
        return dict(self._config)
    
    def update(self, data: Dict[str, Any]) -> 'Config':
        """
        Update multiple configuration values at once.
        
        Args:
            data: Dictionary of values to update (supports nested dicts)
            
        Returns:
            Self for method chaining
        """
        def deep_update(target: dict, source: dict) -> None:
            for key, value in source.items():
                if isinstance(value, dict) and key in target and isinstance(target[key], dict):
                    deep_update(target[key], value)
                else:
                    target[key] = value
        
        deep_update(self._config, data)
        
        if self._auto_save and self._file_path:
            self.save(self._file_path)
        
        return self
    
    def __repr__(self) -> str:
        """String representation."""
        file_str = f", file='{self._file_path}'" if self._file_path else ""
        return f"Config(keys={len(self._config)}{file_str})"
    
    def __contains__(self, key: str) -> bool:
        """Support 'in' operator."""
        return self.has(key)
    
    def __getitem__(self, key: str) -> Any:
        """Support dict-like access."""
        value = self.get(key)
        if value is None and not self.has(key):
            raise KeyError(key)
        return value
    
    def __setitem__(self, key: str, value: Any) -> None:
        """Support dict-like assignment."""
        self.set(key, value)


# Singleton instance for global access
_global_config: Optional[Config] = None


def get_config() -> Config:
    """Get or create global config instance."""
    global _global_config
    if _global_config is None:
        _global_config = Config()
    return _global_config


# Convenience functions that operate on global config
def load(file_path: Union[str, Path]) -> Config:
    """Load configuration from file into global config."""
    return get_config().load(file_path)


def get(key: str, default: Any = None) -> Any:
    """Get configuration value from global config."""
    return get_config().get(key, default)


def set(key: str, value: Any) -> Config:
    """Set configuration value in global config."""
    return get_config().set(key, value)


def save(file_path: Optional[Union[str, Path]] = None) -> Config:
    """Save global configuration to file."""
    return get_config().save(file_path)


# Export classes and functions
__all__ = [
    'Config',
    'get_config',
    'load',
    'get',
    'set',
    'save',
]
