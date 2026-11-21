#!/usr/bin/env python3

# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# -*- coding: utf-8 -*-
"""
NoodlePkg - Noodle Package Manager
Een package manager voor Noodle packages met dependency resolution,
version management en multiple registry support.
"""

import os
import json
import shutil
import hashlib
import urllib.request
import urllib.error
import tempfile
import zipfile
import tarfile
from pathlib import Path
from typing import List, Dict, Optional, Tuple, Any
from dataclasses import dataclass, field
from datetime import datetime
import re
import sys


# ============================================================================
# CONFIGURATION
# ============================================================================

DEFAULT_REGISTRIES = [
    "https://registry.noodle-lang.org",
    "https://packages.noodle-lang.org"
]

NOODLE_TOML_NAME = "noodle.toml"
NOODLE_LOCK_NAME = "noodle.lock"
NOODLE_MODULES_DIR = "noodle_modules"


# ============================================================================
# ERROR MESSAGES (Nederlands)
# ============================================================================

class NoodlePkgFouten:
    """Nederlandse error messages voor NoodlePkg"""
    
    # Package errors
    PACKAGE_NIET_GEVONDEN = "Package '{package}' niet gevonden in registries."
    VERSIE_NIET_GEVONDEN = "Versie '{version}' van package '{package}' niet gevonden."
    PACKAGE_AL_GEINSTALLEERD = "Package '{package}' is al geinstalleerd."
    PACKAGE_NIET_GEINSTALLEERD = "Package '{package}' is niet geinstalleerd."
    
    # Dependency errors
    DEPENDENCY_FOUT = "Kan dependencies van '{package}' niet resolven: {reden}"
    CIRCULAR_DEPENDENCY = "Circulaire dependency gedetecteerd: {keten}"
    DEPENDENCY_CONFLICT = "Dependency conflict: '{dep1}' vereist '{req1}' maar '{dep2}' vereist '{req2}'."
    MISSING_DEPENDENCY = "Ontbrekende dependency: '{package}' vereist '{dependency}'."
    
    # Registry errors
    REGISTRY_NIET_BEREIKBAAR = "Kan registry '{url}' niet bereiken: {reden}"
    REGISTRY_FOUT = "Registry fout: {reden}"
    ONGELDIGE_REGISTRY_URL = "Ongeldige registry URL: '{url}'."
    
    # File errors
    KONFIG_NIET_GEVONDEN = "Geen noodle.toml gevonden in '{pad}'."
    LOCK_FILE_CORRUPT = "Lock file is corrupt: {reden}"
    KON_NIET_SCHRIJVEN = "Kan niet schrijven naar '{pad}': {reden}"
    KON_NIET_LEZEN = "Kan niet lezen van '{pad}': {reden}"
    
    # Project errors
    PROJECT_BESTAAT_AL = "Project '{naam}' bestaat al op '{pad}'."
    ONGELDIGE_PROJECTNAAM = "Ongeldige projectnaam: '{naam}'."
    
    # Version errors
    ONGELDIGE_VERSIE = "Ongeldige versie specificatie: '{versie}'."
    VERSIE_CONFLICT = "Versie conflict voor '{package}': gevraagd {gevraagd}, beschikbaar {beschikbaar}."
    
    # Install errors
    INSTALLATIE_FOUT = "Installatie fout bij '{package}': {reden}"
    DOWNLOAD_FOUT = "Kan package '{package}' niet downloaden: {reden}"
    EXTRACT_FOUT = "Kan package '{package}' niet uitpakken: {reden}"


# ============================================================================
# DATA CLASSES
# ============================================================================

@dataclass
class PackageInfo:
    """Informatie over een package"""
    name: str
    version: str
    description: str = ""
    author: str = ""
    license: str = ""
    homepage: str = ""
    repository: str = ""
    dependencies: Dict[str, str] = field(default_factory=dict)
    dev_dependencies: Dict[str, str] = field(default_factory=dict)
    keywords: List[str] = field(default_factory=list)
    
    def to_dict(self) -> Dict:
        return {
            "name": self.name,
            "version": self.version,
            "description": self.description,
            "author": self.author,
            "license": self.license,
            "homepage": self.homepage,
            "repository": self.repository,
            "dependencies": self.dependencies,
            "dev_dependencies": self.dev_dependencies,
            "keywords": self.keywords
        }
    
    @classmethod
    def from_dict(cls, data: Dict) -> 'PackageInfo':
        return cls(
            name=data.get("name", ""),
            version=data.get("version", ""),
            description=data.get("description", ""),
            author=data.get("author", ""),
            license=data.get("license", ""),
            homepage=data.get("homepage", ""),
            repository=data.get("repository", ""),
            dependencies=data.get("dependencies", {}),
            dev_dependencies=data.get("dev_dependencies", {}),
            keywords=data.get("keywords", [])
        )


@dataclass
class InstalledPackage:
    """Een geinstalleerde package met metadata"""
    name: str
    version: str
    installed_at: str
    source: str  # registry URL
    checksum: str
    dependencies: Dict[str, str] = field(default_factory=dict)
    
    def to_dict(self) -> Dict:
        return {
            "name": self.name,
            "version": self.version,
            "installed_at": self.installed_at,
            "source": self.source,
            "checksum": self.checksum,
            "dependencies": self.dependencies
        }
    
    @classmethod
    def from_dict(cls, data: Dict) -> 'InstalledPackage':
        return cls(
            name=data.get("name", ""),
            version=data.get("version", ""),
            installed_at=data.get("installed_at", ""),
            source=data.get("source", ""),
            checksum=data.get("checksum", ""),
            dependencies=data.get("dependencies", {})
        )


@dataclass
class LockEntry:
    """Entry in het lock file"""
    name: str
    version: str
    resolved: str  # URL waarvandaan gedownload
    integrity: str  # SHA512 hash
    dependencies: List[str] = field(default_factory=list)


# ============================================================================
# VERSION UTILITIES
# ============================================================================

class Version:
    """Semantic versioning utilities"""
    
    SEMVER_PATTERN = re.compile(
        r'^(?P<major>0|[1-9]\d*)'
        r'\.(?P<minor>0|[1-9]\d*)'
        r'\.(?P<patch>0|[1-9]\d*)'
        r'(?:-(?P<prerelease>(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)'
        r'(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?'
        r'(?:\+(?P<buildmetadata>[0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$'
    )
    
    @classmethod
    def parse(cls, version_str: str) -> Tuple[int, int, int, Optional[str]]:
        """Parse een versie string naar components"""
        match = cls.SEMVER_PATTERN.match(version_str.strip().lstrip('v'))
        if not match:
            raise ValueError(NoodlePkgFouten.ONGELDIGE_VERSIE.format(versie=version_str))
        
        groups = match.groupdict()
        return (
            int(groups['major']),
            int(groups['minor']),
            int(groups['patch']),
            groups.get('prerelease')
        )
    
    @classmethod
    def compare(cls, v1: str, v2: str) -> int:
        """Vergelijk twee versies. Returns: -1, 0, of 1"""
        p1 = cls.parse(v1)
        p2 = cls.parse(v2)
        
        # Compare major.minor.patch
        for i in range(3):
            if p1[i] < p2[i]:
                return -1
            if p1[i] > p2[i]:
                return 1
        
        # Prerelease versions have lower precedence
        if p1[3] and not p2[3]:
            return -1
        if not p1[3] and p2[3]:
            return 1
        if p1[3] and p2[3]:
            if p1[3] < p2[3]:
                return -1
            if p1[3] > p2[3]:
                return 1
        
        return 0
    
    @classmethod
    def satisfies(cls, version: str, constraint: str) -> bool:
        """Check of een versie voldoet aan een constraint"""
        constraint = constraint.strip()
        
        # Exact match
        if constraint.startswith('=') or not any(constraint.startswith(c) for c in ['^', '~', '>', '<']):
            target = constraint.lstrip('=').lstrip('v')
            return cls.compare(version, target) == 0
        
        # Caret range (^1.2.3 = >=1.2.3 <2.0.0)
        if constraint.startswith('^'):
            target = constraint[1:].lstrip('v')
            major, minor, patch, _ = cls.parse(target)
            
            if cls.compare(version, target) < 0:
                return False
            
            if major == 0:
                # ^0.x.y behavior
                if minor == 0:
                    return cls.parse(version)[:3] == (major, minor, patch)
                v_major, v_minor, _, _ = cls.parse(version)
                return v_major == major and v_minor == minor
            
            v_major, _, _, _ = cls.parse(version)
            return v_major == major
        
        # Tilde range (~1.2.3 = >=1.2.3 <1.3.0)
        if constraint.startswith('~'):
            target = constraint[1:].lstrip('v')
            major, minor, patch, _ = cls.parse(target)
            
            if cls.compare(version, target) < 0:
                return False
            
            v_major, v_minor, _, _ = cls.parse(version)
            return v_major == major and v_minor == minor
        
        # Comparison operators
        if constraint.startswith('>='):
            return cls.compare(version, constraint[2:].strip()) >= 0
        if constraint.startswith('<='):
            return cls.compare(version, constraint[2:].strip()) <= 0
        if constraint.startswith('>'):
            return cls.compare(version, constraint[1:].strip()) > 0
        if constraint.startswith('<'):
            return cls.compare(version, constraint[1:].strip()) < 0
        
        return False


# ============================================================================
# REGISTRY CLIENT
# ============================================================================

class RegistryClient:
    """Client voor communicatie met package registries"""
    
    def __init__(self, registries: List[str] = None, timeout: int = 30):
        self.registries = registries or DEFAULT_REGISTRIES.copy()
        self.timeout = timeout
        self._cache: Dict[str, Dict] = {}
    
    def fetch_package_info(self, package: str) -> Optional[Dict]:
        """Haal package informatie van registry"""
        cache_key = f"info:{package}"
        if cache_key in self._cache:
            return self._cache[cache_key]
        
        for registry in self.registries:
            try:
                url = f"{registry.rstrip('/')}/packages/{package}"
                data = self._fetch_json(url)
                if data:
                    self._cache[cache_key] = data
                    return data
            except Exception:
                continue
        
        return None
    
    def fetch_versions(self, package: str) -> List[str]:
        """Haal beschikbare versies op"""
        info = self.fetch_package_info(package)
        if not info:
            return []
        
        versions = info.get("versions", {})
        return sorted(versions.keys(), key=lambda v: Version.parse(v), reverse=True)
    
    def download_package(self, package: str, version: str, dest: str) -> Optional[str]:
        """Download een package en return pad naar archive"""
        info = self.fetch_package_info(package)
        if not info:
            return None
        
        versions = info.get("versions", {})
        if version not in versions:
            return None
        
        version_info = versions[version]
        download_url = version_info.get("dist", {}).get("tarball") or version_info.get("tarball")
        
        if not download_url:
            # Construct URL from registry
            for registry in self.registries:
                download_url = f"{registry.rstrip('/')}/packages/{package}/-/{package}-{version}.tgz"
                try:
                    return self._download_file(download_url, dest)
                except Exception:
                    continue
            return None
        
        return self._download_file(download_url, dest)
    
    def search(self, query: str, limit: int = 20) -> List[Dict]:
        """Zoek packages"""
        results = []
        
        for registry in self.registries:
            try:
                url = f"{registry.rstrip('/')}/search?q={urllib.parse.quote(query)}&limit={limit}"
                data = self._fetch_json(url)
                if data and "results" in data:
                    results.extend(data["results"])
            except Exception:
                continue
        
        # Deduplicate by name
        seen = set()
        unique_results = []
        for result in results:
            name = result.get("name", "")
            if name not in seen:
                seen.add(name)
                unique_results.append(result)
        
        return unique_results[:limit]
    
    def _fetch_json(self, url: str) -> Optional[Dict]:
        """Fetch JSON van URL"""
        try:
            req = urllib.request.Request(
                url,
                headers={"Accept": "application/json", "User-Agent": "NoodlePkg/1.0"}
            )
            with urllib.request.urlopen(req, timeout=self.timeout) as response:
                return json.loads(response.read().decode('utf-8'))
        except Exception as e:
            raise ConnectionError(
                NoodlePkgFouten.REGISTRY_NIET_BEREIKBAAR.format(
                    url=url, reden=str(e)
                )
            )
    
    def _download_file(self, url: str, dest: str) -> str:
        """Download bestand naar bestemming"""
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "NoodlePkg/1.0"})
            filename = os.path.join(dest, os.path.basename(url))
            
            with urllib.request.urlopen(req, timeout=self.timeout) as response:
                with open(filename, 'wb') as f:
                    f.write(response.read())
            
            return filename
        except Exception as e:
            raise IOError(
                NoodlePkgFouten.DOWNLOAD_FOUT.format(package=url, reden=str(e))
            )


# ============================================================================
# DEPENDENCY RESOLVER
# ============================================================================

class DependencyResolver:
    """Resolves package dependencies"""
    
    def __init__(self, registry_client: RegistryClient):
        self.registry = registry_client
        self._resolved: Dict[str, str] = {}
        self._resolving: set = set()  # Track packages being resolved (circular detection)
    
    def resolve(self, dependencies: Dict[str, str]) -> Dict[str, str]:
        """
        Resolve alle dependencies recursief.
        Returns dict van package -> versie
        """
        self._resolved = {}
        self._resolving = set()
        
        for package, constraint in dependencies.items():
            self._resolve_package(package, constraint)
        
        return self._resolved
    
    def _resolve_package(self, package: str, constraint: str) -> str:
        """Resolve een enkele package en zijn dependencies"""
        # Check voor circular dependency
        if package in self._resolving:
            raise ValueError(
                NoodlePkgFouten.CIRCULAR_DEPENDENCY.format(keten=package)
            )
        
        # Al resolved?
        if package in self._resolved:
            resolved_version = self._resolved[package]
            if not Version.satisfies(resolved_version, constraint):
                raise ValueError(
                    NoodlePkgFouten.DEPENDENCY_CONFLICT.format(
                        dep1=package, req1=constraint,
                        dep2="resolved", req2=resolved_version
                    )
                )
            return resolved_version
        
        self._resolving.add(package)
        
        try:
            # Haal beschikbare versies op
            versions = self.registry.fetch_versions(package)
            if not versions:
                raise ValueError(
                    NoodlePkgFouten.PACKAGE_NIET_GEVONDEN.format(package=package)
                )
            
            # Vind beste versie die voldoet aan constraint
            best_version = None
            for version in versions:
                if Version.satisfies(version, constraint):
                    if best_version is None or Version.compare(version, best_version) > 0:
                        best_version = version
            
            if best_version is None:
                raise ValueError(
                    NoodlePkgFouten.VERSIE_NIET_GEVONDEN.format(
                        version=constraint, package=package
                    )
                )
            
            # Resolve dependencies van deze package
            info = self.registry.fetch_package_info(package)
            if info:
                version_info = info.get("versions", {}).get(best_version, {})
                sub_deps = version_info.get("dependencies", {})
                
                for sub_package, sub_constraint in sub_deps.items():
                    self._resolve_package(sub_package, sub_constraint)
            
            self._resolved[package] = best_version
            return best_version
            
        finally:
            self._resolving.discard(package)
    
    def get_dependency_tree(self, package: str, version: str = None) -> Dict:
        """Bouw een dependency tree"""
        info = self.registry.fetch_package_info(package)
        if not info:
            return {}
        
        if not version:
            versions = self.registry.fetch_versions(package)
            version = versions[0] if versions else None
        
        if not version:
            return {}
        
        version_info = info.get("versions", {}).get(version, {})
        dependencies = version_info.get("dependencies", {})
        
        tree = {
            "name": package,
            "version": version,
            "dependencies": []
        }
        
        for dep_name, dep_constraint in dependencies.items():
            dep_versions = self.registry.fetch_versions(dep_name)
            dep_version = None
            for v in dep_versions:
                if Version.satisfies(v, dep_constraint):
                    dep_version = v
                    break
            
            if dep_version:
                tree["dependencies"].append(
                    self.get_dependency_tree(dep_name, dep_version)
                )
        
        return tree


# ============================================================================
# CONFIG MANAGER
# ============================================================================

class ConfigManager:
    """Beheert noodle.toml en noodle.lock files"""
    
    def __init__(self, project_path: str = "."):
        self.project_path = Path(project_path).resolve()
        self.config_path = self.project_path / NOODLE_TOML_NAME
        self.lock_path = self.project_path / NOODLE_LOCK_NAME
        self.modules_path = self.project_path / NOODLE_MODULES_DIR
    
    def load_config(self) -> Dict:
        """Laad noodle.toml"""
        if not self.config_path.exists():
            return {}
        
        try:
            content = self.config_path.read_text(encoding='utf-8')
            return self._parse_toml(content)
        except Exception as e:
            raise IOError(
                NoodlePkgFouten.KON_NIET_LEZEN.format(
                    pad=str(self.config_path), reden=str(e)
                )
            )
    
    def save_config(self, config: Dict) -> bool:
        """Sla noodle.toml op"""
        try:
            content = self._serialize_toml(config)
            self.config_path.write_text(content, encoding='utf-8')
            return True
        except Exception as e:
            raise IOError(
                NoodlePkgFouten.KON_NIET_SCHRIJVEN.format(
                    pad=str(self.config_path), reden=str(e)
                )
            )
    
    def load_lock(self) -> Dict:
        """Laad noodle.lock"""
        if not self.lock_path.exists():
            return {}
        
        try:
            content = self.lock_path.read_text(encoding='utf-8')
            return json.loads(content)
        except json.JSONDecodeError as e:
            raise ValueError(
                NoodlePkgFouten.LOCK_FILE_CORRUPT.format(reden=str(e))
            )
        except Exception as e:
            raise IOError(
                NoodlePkgFouten.KON_NIET_LEZEN.format(
                    pad=str(self.lock_path), reden=str(e)
                )
            )
    
    def save_lock(self, lock_data: Dict) -> bool:
        """Sla noodle.lock op"""
        try:
            lock_data["lockfileVersion"] = 1
            lock_data["generatedAt"] = datetime.now().isoformat()
            content = json.dumps(lock_data, indent=2, ensure_ascii=False)
            self.lock_path.write_text(content, encoding='utf-8')
            return True
        except Exception as e:
            raise IOError(
                NoodlePkgFouten.KON_NIET_SCHRIJVEN.format(
                    pad=str(self.lock_path), reden=str(e)
                )
            )
    
    def init_project(self, name: str, description: str = "", version: str = "0.1.0") -> bool:
        """Initialiseer een nieuw project"""
        if self.config_path.exists():
            raise ValueError(
                NoodlePkgFouten.PROJECT_BESTAAT_AL.format(
                    naam=name, pad=str(self.project_path)
                )
            )
        
        # Valideer projectnaam
        if not re.match(r'^[a-z][a-z0-9_-]*$', name.lower()):
            raise ValueError(
                NoodlePkgFouten.ONGELDIGE_PROJECTNAAM.format(naam=name)
            )
        
        config = {
            "package": {
                "name": name,
                "version": version,
                "description": description,
                "author": "",
                "license": "MIT"
            },
            "dependencies": {},
            "dev_dependencies": {},
            "scripts": {},
            "noodle": {
                "version": "1.0"
            }
        }
        
        self.save_config(config)
        
        # Maak modules directory
        self.modules_path.mkdir(exist_ok=True)
        
        return True
    
    def add_dependency(self, package: str, version: str, dev: bool = False) -> bool:
        """Voeg dependency toe aan config"""
        config = self.load_config()
        
        if dev:
            if "dev_dependencies" not in config:
                config["dev_dependencies"] = {}
            config["dev_dependencies"][package] = version
        else:
            if "dependencies" not in config:
                config["dependencies"] = {}
            config["dependencies"][package] = version
        
        return self.save_config(config)
    
    def remove_dependency(self, package: str, dev: bool = False) -> bool:
        """Verwijder dependency uit config"""
        config = self.load_config()
        
        key = "dev_dependencies" if dev else "dependencies"
        if key in config and package in config[key]:
            del config[key][package]
            return self.save_config(config)
        
        return False
    
    def _parse_toml(self, content: str) -> Dict:
        """Simpele TOML parser"""
        result = {}
        current_section = result
        current_section_name = None
        
        for line in content.split('\n'):
            line = line.strip()
            
            # Skip empty lines and comments
            if not line or line.startswith('#'):
                continue
            
            # Section header
            if line.startswith('[') and line.endswith(']'):
                section_name = line[1:-1].strip()
                parts = section_name.split('.')
                current_section = result
                for part in parts:
                    if part not in current_section:
                        current_section[part] = {}
                    current_section = current_section[part]
                continue
            
            # Key-value pair
            if '=' in line:
                key, value = line.split('=', 1)
                key = key.strip()
                value = value.strip()
                
                # Parse value
                if value.startswith('"') and value.endswith('"'):
                    value = value[1:-1]
                elif value.startswith("'") and value.endswith("'"):
                    value = value[1:-1]
                elif value == 'true':
                    value = True
                elif value == 'false':
                    value = False
                elif value.isdigit():
                    value = int(value)
                elif re.match(r'^-?\d+\.\d+$', value):
                    value = float(value)
                
                current_section[key] = value
        
        return result
    
    def _serialize_toml(self, data: Dict, prefix: str = "") -> str:
        """Serialize dict naar TOML"""
        lines = []
        simple_keys = []
        table_keys = []
        
        for key, value in data.items():
            if isinstance(value, dict):
                table_keys.append(key)
            else:
                simple_keys.append(key)
        
        # Write simple key-value pairs first
        for key in simple_keys:
            value = data[key]
            if isinstance(value, str):
                lines.append(f'{key} = "{value}"')
            elif isinstance(value, bool):
                lines.append(f'{key} = {str(value).lower()}')
            elif isinstance(value, (int, float)):
                lines.append(f'{key} = {value}')
        
        if simple_keys and table_keys:
            lines.append("")
        
        # Write tables
        for key in table_keys:
            value = data[key]
            full_key = f"{prefix}.{key}" if prefix else key
            lines.append(f"[{full_key}]")
            lines.append(self._serialize_toml(value, full_key))
            lines.append("")
        
        return '\n'.join(lines).rstrip() + '\n'


# ============================================================================
# INSTALLER
# ============================================================================

class Installer:
    """Installeert packages"""
    
    def __init__(self, config_manager: ConfigManager, registry_client: RegistryClient):
        self.config = config_manager
        self.registry = registry_client
        self.resolver = DependencyResolver(registry_client)
    
    def install(self, package: str, version: str = None) -> bool:
        """Installeer een package"""
        # Resolve versie
        constraint = version or "*"
        
        versions = self.registry.fetch_versions(package)
        if not versions:
            raise ValueError(
                NoodlePkgFouten.PACKAGE_NIET_GEVONDEN.format(package=package)
            )
        
        target_version = None
        for v in versions:
            if version is None or Version.satisfies(v, version):
                target_version = v
                break
        
        if not target_version:
            raise ValueError(
                NoodlePkgFouten.VERSIE_NIET_GEVONDEN.format(
                    version=version, package=package
                )
            )
        
        # Resolve alle dependencies
        deps_to_install = self.resolver.resolve({package: target_version})
        
        # Installeer alle packages
        lock_data = self.config.load_lock()
        if "packages" not in lock_data:
            lock_data["packages"] = {}
        
        for pkg_name, pkg_version in deps_to_install.items():
            if not self._install_single_package(pkg_name, pkg_version, lock_data):
                return False
        
        # Update lock file
        self.config.save_lock(lock_data)
        
        # Update config
        self.config.add_dependency(package, f"^{target_version}")
        
        return True
    
    def _install_single_package(self, package: str, version: str, lock_data: Dict) -> bool:
        """Installeer een enkele package"""
        modules_dir = self.config.modules_path
        modules_dir.mkdir(exist_ok=True)
        
        package_dir = modules_dir / package
        
        # Check of al geinstalleerd
        if package_dir.exists():
            existing = lock_data.get("packages", {}).get(package, {})
            if existing.get("version") == version:
                return True  # Al geinstalleerd
        
        # Download
        with tempfile.TemporaryDirectory() as tmpdir:
            archive = self.registry.download_package(package, version, tmpdir)
            if not archive:
                raise IOError(
                    NoodlePkgFouten.DOWNLOAD_FOUT.format(
                        package=package, reden="Kon archive niet downloaden"
                    )
                )
            
            # Calculate checksum
            checksum = self._calculate_checksum(archive)
            
            # Extract
            if package_dir.exists():
                shutil.rmtree(package_dir)
            
            self._extract_archive(archive, str(package_dir))
            
            # Update lock data
            info = self.registry.fetch_package_info(package)
            version_info = info.get("versions", {}).get(version, {})
            
            lock_data["packages"][package] = {
                "version": version,
                "resolved": info.get("registry", ""),
                "integrity": f"sha512-{checksum}",
                "dependencies": list(version_info.get("dependencies", {}).keys())
            }
        
        return True
    
    def uninstall(self, package: str) -> bool:
        """Verwijder een package"""
        package_dir = self.config.modules_path / package
        
        if not package_dir.exists():
            raise ValueError(
                NoodlePkgFouten.PACKAGE_NIET_GEINSTALLEERD.format(package=package)
            )
        
        # Verwijder directory
        shutil.rmtree(package_dir)
        
        # Update lock file
        lock_data = self.config.load_lock()
        if package in lock_data.get("packages", {}):
            del lock_data["packages"][package]
            self.config.save_lock(lock_data)
        
        # Update config
        self.config.remove_dependency(package)
        
        return True
    
    def update(self, package: str = None) -> bool:
        """Update een package (of alle packages)"""
        if package:
            return self._update_single(package)
        else:
            return self._update_all()
    
    def _update_single(self, package: str) -> bool:
        """Update een enkele package"""
        versions = self.registry.fetch_versions(package)
        if not versions:
            raise ValueError(
                NoodlePkgFouten.PACKAGE_NIET_GEVONDEN.format(package=package)
            )
        
        latest = versions[0]
        return self.install(package, latest)
    
    def _update_all(self) -> bool:
        """Update alle geinstalleerde packages"""
        lock_data = self.config.load_lock()
        packages = lock_data.get("packages", {})
        
        success = True
        for package in packages:
            try:
                self._update_single(package)
            except Exception as e:
                print(f"Waarschuwing: Kon {package} niet updaten: {e}")
                success = False
        
        return success
    
    def install_from_lock(self) -> bool:
        """Installeer alle packages uit lock file"""
        lock_data = self.config.load_lock()
        packages = lock_data.get("packages", {})
        
        if not packages:
            print("Geen packages om te installeren.")
            return True
        
        success = True
        for package, info in packages.items():
            try:
                version = info.get("version")
                if not self._install_single_package(package, version, lock_data):
                    success = False
            except Exception as e:
                print(f"Fout bij installeren van {package}: {e}")
                success = False
        
        return success
    
    def _calculate_checksum(self, filepath: str) -> str:
        """Bereken SHA512 checksum"""
        sha512 = hashlib.sha512()
        with open(filepath, 'rb') as f:
            for chunk in iter(lambda: f.read(8192), b''):
                sha512.update(chunk)
        return sha512.hexdigest()
    
    def _extract_archive(self, archive: str, dest: str) -> bool:
        """Extract archive naar bestemming"""
        try:
            if archive.endswith('.tgz') or archive.endswith('.tar.gz'):
                with tarfile.open(archive, 'r:gz') as tar:
                    # Handle npm-style packages (package/ prefix)
                    members = tar.getmembers()
                    has_package_prefix = any(m.name.startswith('package/') for m in members)
                    
                    for member in members:
                        if has_package_prefix:
                            member.name = member.name.replace('package/', '', 1)
                            if not member.name:
                                continue
                        tar.extract(member, dest)
                        
            elif archive.endswith('.zip'):
                with zipfile.ZipFile(archive, 'r') as zf:
                    # Check for package/ prefix
                    names = zf.namelist()
                    has_package_prefix = any(n.startswith('package/') for n in names)
                    
                    for name in names:
                        if has_package_prefix:
                            target = name.replace('package/', '', 1)
                        else:
                            target = name
                        
                        if not target:
                            continue
                        
                        target_path = os.path.join(dest, target)
                        
                        if name.endswith('/'):
                            os.makedirs(target_path, exist_ok=True)
                        else:
                            os.makedirs(os.path.dirname(target_path), exist_ok=True)
                            with zf.open(name) as src, open(target_path, 'wb') as dst:
                                dst.write(src.read())
            else:
                raise ValueError(
                    NoodlePkgFouten.EXTRACT_FOUT.format(
                        package=archive, reden="Onbekend archive formaat"
                    )
                )
            
            return True
        except Exception as e:
            raise ValueError(
                NoodlePkgFouten.EXTRACT_FOUT.format(
                    package=archive, reden=str(e)
                )
            )


# ============================================================================
# MAIN PACKAGE CLASS
# ============================================================================

class NoodlePkg:
    """Noodle Package Manager - Hoofdklasse"""
    
    def __init__(self, project_path: str = ".", registries: List[str] = None):
        """
        Initialiseer NoodlePkg.
        
        Args:
            project_path: Pad naar project (default: huidige directory)
            registries: Lijst van registry URLs (default: DEFAULT_REGISTRIES)
        """
        self.config = ConfigManager(project_path)
        self.registry = RegistryClient(registries)
        self.installer = Installer(self.config, self.registry)
    
    # ========================================================================
    # Package Operations
    # ========================================================================
    
    def install(self, package: str, version: str = None) -> bool:
        """
        Installeer een package.
        
        Args:
            package: Naam van de package
            version: Versie specificatie (optioneel)
            
        Returns:
            True als installatie succesvol
        """
        try:
            return self.installer.install(package, version)
        except Exception as e:
            print(f"Installatie fout: {e}")
            return False
    
    def uninstall(self, package: str) -> bool:
        """
        Verwijder een package.
        
        Args:
            package: Naam van de package
            
        Returns:
            True als verwijdering succesvol
        """
        try:
            return self.installer.uninstall(package)
        except Exception as e:
            print(f"Verwijder fout: {e}")
            return False
    
    def update(self, package: str = None) -> bool:
        """
        Update een package of alle packages.
        
        Args:
            package: Naam van de package (optioneel, update alles als niet opgegeven)
            
        Returns:
            True als update succesvol
        """
        try:
            return self.installer.update(package)
        except Exception as e:
            print(f"Update fout: {e}")
            return False
    
    def list_installed(self) -> List[Dict]:
        """
        Lijst van geinstalleerde packages.
        
        Returns:
            Lijst met package informatie
        """
        lock_data = self.config.load_lock()
        packages = lock_data.get("packages", {})
        
        result = []
        for name, info in packages.items():
            result.append({
                "name": name,
                "version": info.get("version", "onbekend"),
                "resolved": info.get("resolved", ""),
                "dependencies": info.get("dependencies", [])
            })
        
        return result
    
    def search(self, query: str) -> List[Dict]:
        """
        Zoek packages.
        
        Args:
            query: Zoekterm
            
        Returns:
            Lijst met gevonden packages
        """
        try:
            return self.registry.search(query)
        except Exception as e:
            print(f"Zoek fout: {e}")
            return []
    
    # ========================================================================
    # Package Info
    # ========================================================================
    
    def info(self, package: str) -> Dict:
        """
        Informatie over een package.
        
        Args:
            package: Naam van de package
            
        Returns:
            Package informatie
        """
        data = self.registry.fetch_package_info(package)
        if not data:
            return {}
        
        versions = self.registry.fetch_versions(package)
        
        return {
            "name": data.get("name", package),
            "description": data.get("description", ""),
            "author": data.get("author", ""),
            "license": data.get("license", ""),
            "homepage": data.get("homepage", ""),
            "repository": data.get("repository", ""),
            "latest_version": versions[0] if versions else "onbekend",
            "versions": versions[:10],  # Laatste 10 versies
            "keywords": data.get("keywords", [])
        }
    
    def dependencies(self, package: str) -> List[str]:
        """
        Lijst van dependencies van een package.
        
        Args:
            package: Naam van de package
            
        Returns:
            Lijst met dependency namen
        """
        info = self.registry.fetch_package_info(package)
        if not info:
            return []
        
        versions = self.registry.fetch_versions(package)
        if not versions:
            return []
        
        latest = versions[0]
        version_info = info.get("versions", {}).get(latest, {})
        
        return list(version_info.get("dependencies", {}).keys())
    
    def outdated(self) -> List[Dict]:
        """
        Lijst van verouderde packages.
        
        Returns:
            Lijst met verouderde packages en beschikbare updates
        """
        lock_data = self.config.load_lock()
        packages = lock_data.get("packages", {})
        
        outdated_list = []
        
        for name, info in packages.items():
            current_version = info.get("version")
            if not current_version:
                continue
            
            versions = self.registry.fetch_versions(name)
            if not versions:
                continue
            
            latest = versions[0]
            
            if Version.compare(latest, current_version) > 0:
                outdated_list.append({
                    "name": name,
                    "current": current_version,
                    "latest": latest
                })
        
        return outdated_list
    
    # ========================================================================
    # Configuration
    # ========================================================================
    
    def add_registry(self, url: str) -> bool:
        """
        Voeg een registry toe.
        
        Args:
            url: URL van de registry
            
        Returns:
            True als toevoegen succesvol
        """
        # Valideer URL
        if not url.startswith(('http://', 'https://')):
            raise ValueError(NoodlePkgFouten.ONGELDIGE_REGISTRY_URL.format(url=url))
        
        if url in self.registry.registries:
            return True  # Al toegevoegd
        
        self.registry.registries.append(url)
        return True
    
    def set_registry(self, url: str) -> bool:
        """
        Stel de primaire registry in.
        
        Args:
            url: URL van de registry
            
        Returns:
            True als instellen succesvol
        """
        # Valideer URL
        if not url.startswith(('http://', 'https://')):
            raise ValueError(NoodlePkgFouten.ONGELDIGE_REGISTRY_URL.format(url=url))
        
        # Verwijder als al bestaat, voeg toe aan begin
        if url in self.registry.registries:
            self.registry.registries.remove(url)
        
        self.registry.registries.insert(0, url)
        return True
    
    def get_registries(self) -> List[str]:
        """
        Haal lijst van geconfigureerde registries.
        
        Returns:
            Lijst met registry URLs
        """
        return self.registry.registries.copy()
    
    # ========================================================================
    # Project Management
    # ========================================================================
    
    def init_project(self, name: str, path: str = ".") -> bool:
        """
        Initialiseer een nieuw Noodle project.
        
        Args:
            name: Naam van het project
            path: Pad waar project gemaakt wordt (default: huidige directory)
            
        Returns:
            True als initialisatie succesvol
        """
        try:
            # Update project path
            self.config = ConfigManager(path)
            self.installer = Installer(self.config, self.registry)
            
            return self.config.init_project(name)
        except Exception as e:
            print(f"Project initialisatie fout: {e}")
            return False
    
    def add_dependency(self, package: str, version: str) -> bool:
        """
        Voeg dependency toe aan project config.
        
        Args:
            package: Naam van de package
            version: Versie specificatie
            
        Returns:
            True als toevoegen succesvol
        """
        return self.config.add_dependency(package, version)
    
    def remove_dependency(self, package: str) -> bool:
        """
        Verwijder dependency uit project config.
        
        Args:
            package: Naam van de package
            
        Returns:
            True als verwijdering succesvol
        """
        return self.config.remove_dependency(package)
    
    def install_from_lock(self) -> bool:
        """
        Installeer alle packages uit lock file.
        
        Returns:
            True als alle installaties succesvol
        """
        return self.installer.install_from_lock()
    
    # ========================================================================
    # Utility Methods
    # ========================================================================
    
    def get_version(self) -> str:
        """Return NoodlePkg versie"""
        return "1.0.0"
    
    def validate_project(self) -> Tuple[bool, List[str]]:
        """
        Valideer project configuratie.
        
        Returns:
            Tuple van (is_geldig, lijst_met_fouten)
        """
        errors = []
        
        # Check config file
        if not self.config.config_path.exists():
            errors.append(f"Configuratie bestand niet gevonden: {self.config.config_path}")
            return (False, errors)
        
        try:
            config = self.config.load_config()
            
            # Check verplichte velden
            package_info = config.get("package", {})
            if not package_info.get("name"):
                errors.append("Package naam is verplicht")
            if not package_info.get("version"):
                errors.append("Package versie is verplicht")
            
        except Exception as e:
            errors.append(f"Fout bij laden configuratie: {e}")
        
        return (len(errors) == 0, errors)


# ============================================================================
# CLI COMMANDS
# ============================================================================

def _get_pkg(project_path: str = ".") -> NoodlePkg:
    """Helper om NoodlePkg instance te maken"""
    return NoodlePkg(project_path)


def noodlepkg_install(args: List[str]):
    """
    Installeer packages.
    
    Usage: noodlepkg install [package] [@version]
    
    Voorbeelden:
        noodlepkg install              # Installeer alle dependencies
        noodlepkg install http-client  # Installeer http-client
        noodlepkg install http-client @1.2.0  # Specifieke versie
    """
    if not args:
        # Installeer alle dependencies
        pkg = _get_pkg()
        if pkg.install_from_lock():
            print("Alle dependencies geinstalleerd.")
        else:
            print("Fout bij installeren dependencies.")
        return
    
    # Parse package en version
    package = args[0]
    version = None
    
    if len(args) >= 2 and args[1].startswith('@'):
        version = args[1][1:]
    elif len(args) >= 2:
        version = args[1]
    
    pkg = _get_pkg()
    if pkg.install(package, version):
        print(f"Package '{package}' succesvol geinstalleerd.")
    else:
        print(f"Fout bij installeren van '{package}'.")


def noodlepkg_uninstall(args: List[str]):
    """
    Verwijder packages.
    
    Usage: noodlepkg uninstall <package>
    
    Voorbeeld:
        noodlepkg uninstall http-client
    """
    if not args:
        print("Gebruik: noodlepkg uninstall <package>")
        return
    
    package = args[0]
    pkg = _get_pkg()
    
    if pkg.uninstall(package):
        print(f"Package '{package}' succesvol verwijderd.")
    else:
        print(f"Fout bij verwijderen van '{package}'.")


def noodlepkg_update(args: List[str]):
    """
    Update packages.
    
    Usage: noodlepkg update [package]
    
    Voorbeelden:
        noodlepkg update              # Update alle packages
        noodlepkg update http-client  # Update specifieke package
    """
    package = args[0] if args else None
    pkg = _get_pkg()
    
    if pkg.update(package):
        if package:
            print(f"Package '{package}' succesvol geupdate.")
        else:
            print("Alle packages succesvol geupdate.")
    else:
        print("Fout bij updaten.")


def noodlepkg_list(args: List[str]):
    """
    Toon geinstalleerde packages.
    
    Usage: noodlepkg list
    
    Opties:
        --outdated  Toon alleen verouderde packages
    """
    pkg = _get_pkg()
    
    if "--outdated" in args:
        outdated = pkg.outdated()
        if not outdated:
            print("Alle packages zijn up-to-date.")
            return
        
        print("Verouderde packages:")
        print("-" * 50)
        for item in outdated:
            print(f"  {item['name']}")
            print(f"    Huidig: {item['current']}")
            print(f"    Laatst: {item['latest']}")
            print()
    else:
        packages = pkg.list_installed()
        if not packages:
            print("Geen packages geinstalleerd.")
            return
        
        print("Geinstalleerde packages:")
        print("-" * 50)
        for item in packages:
            deps = ", ".join(item.get("dependencies", []))
            deps_str = f" (deps: {deps})" if deps else ""
            print(f"  {item['name']}@{item['version']}{deps_str}")


def noodlepkg_search(args: List[str]):
    """
    Zoek packages.
    
    Usage: noodlepkg search <query>
    
    Voorbeeld:
        noodlepkg search http
    """
    if not args:
        print("Gebruik: noodlepkg search <query>")
        return
    
    query = " ".join(args)
    pkg = _get_pkg()
    
    results = pkg.search(query)
    
    if not results:
        print(f"Geen packages gevonden voor '{query}'.")
        return
    
    print(f"Gevonden packages voor '{query}':")
    print("-" * 50)
    for item in results:
        print(f"  {item.get('name', 'onbekend')}")
        desc = item.get('description', '')
        if desc:
            print(f"    {desc[:60]}{'...' if len(desc) > 60 else ''}")
        print()


def noodlepkg_init(args: List[str]):
    """
    Initialiseer een nieuw project.
    
    Usage: noodlepkg init <naam> [pad]
    
    Voorbeeld:
        noodlepkg init mijn-project
        noodlepkg init mijn-project ./projects
    """
    if not args:
        print("Gebruik: noodlepkg init <naam> [pad]")
        return
    
    name = args[0]
    path = args[1] if len(args) >= 2 else "."
    
    pkg = _get_pkg(path)
    
    if pkg.init_project(name, path):
        print(f"Project '{name}' succesvol geinitialiseerd in '{path}'.")
        print(f"  Gemaakt: {path}/noodle.toml")
        print(f"  Gemaakt: {path}/noodle_modules/")
    else:
        print(f"Fout bij initialiseren van project '{name}'.")


def noodlepkg_info(args: List[str]):
    """
    Toon informatie over een package.
    
    Usage: noodlepkg info <package>
    
    Voorbeeld:
        noodlepkg info http-client
    """
    if not args:
        print("Gebruik: noodlepkg info <package>")
        return
    
    package = args[0]
    pkg = _get_pkg()
    
    info = pkg.info(package)
    
    if not info:
        print(f"Package '{package}' niet gevonden.")
        return
    
    print(f"Package: {info.get('name', package)}")
    print("-" * 50)
    print(f"  Beschrijving: {info.get('description', 'geen')}")
    print(f"  Auteur: {info.get('author', 'onbekend')}")
    print(f"  Licentie: {info.get('license', 'onbekend')}")
    print(f"  Laatste versie: {info.get('latest_version', 'onbekend')}")
    
    if info.get('homepage'):
        print(f"  Homepage: {info['homepage']}")
    
    versions = info.get('versions', [])
    if versions:
        print(f"  Beschikbare versies: {', '.join(versions)}")
    
    keywords = info.get('keywords', [])
    if keywords:
        print(f"  Keywords: {', '.join(keywords)}")


def noodlepkg_registry(args: List[str]):
    """
    Beheer registries.
    
    Usage:
        noodlepkg registry list         # Toon registries
        noodlepkg registry add <url>    # Voeg registry toe
        noodlepkg registry set <url>    # Stel primaire registry in
    """
    if not args:
        print("Gebruik:")
        print("  noodlepkg registry list         # Toon registries")
        print("  noodlepkg registry add <url>    # Voeg registry toe")
        print("  noodlepkg registry set <url>    # Stel primaire registry in")
        return
    
    command = args[0]
    pkg = _get_pkg()
    
    if command == "list":
        registries = pkg.get_registries()
        print("Geconfigureerde registries:")
        for i, url in enumerate(registries, 1):
            marker = " (primair)" if i == 1 else ""
            print(f"  {i}. {url}{marker}")
    
    elif command == "add":
        if len(args) < 2:
            print("Gebruik: noodlepkg registry add <url>")
            return
        
        url = args[1]
        if pkg.add_registry(url):
            print(f"Registry '{url}' toegevoegd.")
        else:
            print(f"Fout bij toevoegen van registry.")
    
    elif command == "set":
        if len(args) < 2:
            print("Gebruik: noodlepkg registry set <url>")
            return
        
        url = args[1]
        if pkg.set_registry(url):
            print(f"Primaire registry ingesteld op '{url}'.")
        else:
            print(f"Fout bij instellen van registry.")
    
    else:
        print(f"Onbekend commando: {command}")


def noodlepkg_outdated(args: List[str]):
    """
    Toon verouderde packages.
    
    Usage: noodlepkg outdated
    """
    pkg = _get_pkg()
    outdated = pkg.outdated()
    
    if not outdated:
        print("Alle packages zijn up-to-date.")
        return
    
    print("Verouderde packages:")
    print("-" * 50)
    for item in outdated:
        print(f"  {item['name']}")
        print(f"    Huidig: {item['current']}")
        print(f"    Laatst: {item['latest']}")
        print()


def noodlepkg_validate(args: List[str]):
    """
    Valideer project configuratie.
    
    Usage: noodlepkg validate
    """
    pkg = _get_pkg()
    is_valid, errors = pkg.validate_project()
    
    if is_valid:
        print("Project configuratie is geldig.")
    else:
        print("Validatie fouten:")
        for error in errors:
            print(f"  - {error}")


def noodlepkg_help(args: List[str]):
    """Toon hulp informatie"""
    print("NoodlePkg - Noodle Package Manager")
    print()
    print("Commando's:")
    print("  install [package] [@version]  Installeer package(s)")
    print("  uninstall <package>           Verwijder package")
    print("  update [package]              Update package(s)")
    print("  list [--outdated]             Toon geinstalleerde packages")
    print("  search <query>                Zoek packages")
    print("  init <naam> [pad]             Initialiseer nieuw project")
    print("  info <package>                Toon package informatie")
    print("  outdated                      Toon verouderde packages")
    print("  registry <cmd> [url]          Beheer registries")
    print("  validate                      Valideer project configuratie")
    print("  help                          Toon deze hulp")
    print()
    print("Voorbeelden:")
    print("  noodlepkg init mijn-project")
    print("  noodlepkg install http-client")
    print("  noodlepkg install http-client @1.2.0")
    print("  noodlepkg search database")
    print("  noodlepkg list")
    print("  noodlepkg update")
    print()
    print(f"Versie: 1.0.0")


def main():
    """Main entry point voor CLI"""
    if len(sys.argv) < 2:
        noodlepkg_help([])
        return
    
    command = sys.argv[1]
    args = sys.argv[2:]
    
    commands = {
        "install": noodlepkg_install,
        "uninstall": noodlepkg_uninstall,
        "remove": noodlepkg_uninstall,  # Alias
        "update": noodlepkg_update,
        "upgrade": noodlepkg_update,  # Alias
        "list": noodlepkg_list,
        "ls": noodlepkg_list,  # Alias
        "search": noodlepkg_search,
        "find": noodlepkg_search,  # Alias
        "init": noodlepkg_init,
        "new": noodlepkg_init,  # Alias
        "info": noodlepkg_info,
        "show": noodlepkg_info,  # Alias
        "outdated": noodlepkg_outdated,
        "registry": noodlepkg_registry,
        "validate": noodlepkg_validate,
        "help": noodlepkg_help,
        "--help": noodlepkg_help,
        "-h": noodlepkg_help,
    }
    
    handler = commands.get(command)
    if handler:
        handler(args)
    else:
        print(f"Onbekend commando: {command}")
        print("Gebruik 'noodlepkg help' voor meer informatie.")


if __name__ == "__main__":
    main()

