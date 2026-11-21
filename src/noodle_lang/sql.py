# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleLang SQL Module - Database connectivity for NoodleLang

Provides SQLite support with connection string parsing,
prepared statements, and context manager support.
"""

import sqlite3
from typing import Optional, List, Any, Dict, Tuple, Union
from contextlib import contextmanager
import re
import os


class SQLConnectionError(Exception):
    """Exception raised for SQL connection errors."""
    pass


class SQLQueryError(Exception):
    """Exception raised for SQL query errors."""
    pass


class SQLConnection:
    """
    SQL Connection class for database operations.
    
    Supports SQLite databases with connection string parsing,
    prepared statements, and context manager protocol.
    
    Usage:
        conn = SQLConnection("sqlite:///path/to/database.db")
        conn.execute("SELECT * FROM users WHERE id = ?", [1])
        results = conn.fetchall()
        conn.close()
        
        # Or with context manager:
        with SQLConnection("sqlite:///database.db") as conn:
            conn.execute("SELECT * FROM users")
            print(conn.fetchall())
    """
    
    # Connection string patterns
    SQLITE_PATTERN = re.compile(r'^sqlite:///(.+)$')
    
    def __init__(self, connection_string: str):
        """
        Initialize a database connection.
        
        Args:
            connection_string: Database connection string.
                Format: sqlite:///path/to/database.db
                For in-memory: sqlite:///:memory:
        
        Raises:
            SQLConnectionError: If connection cannot be established.
        """
        self._connection_string = connection_string
        self._connection: Optional[sqlite3.Connection] = None
        self._cursor: Optional[sqlite3.Cursor] = None
        self._last_result: Optional[List[Tuple]] = None
        self._row_factory: Optional[str] = None
        
        self._connect()
    
    def _parse_connection_string(self) -> Tuple[str, Dict[str, Any]]:
        """
        Parse the connection string and return database type and parameters.
        
        Returns:
            Tuple of (db_type, params)
        
        Raises:
            SQLConnectionError: If connection string format is invalid.
        """
        # SQLite connection string parsing
        match = self.SQLITE_PATTERN.match(self._connection_string)
        if match:
            db_path = match.group(1)
            return ('sqlite', {'database': db_path})
        
        # Default to SQLite with direct path
        if not self._connection_string.startswith(('postgresql://', 'mysql://', 'oracle://')):
            return ('sqlite', {'database': self._connection_string})
        
        raise SQLConnectionError(
            f"Unsupported connection string format: {self._connection_string}. "
            "Currently only SQLite is supported. Format: sqlite:///path/to/database.db"
        )
    
    def _connect(self) -> None:
        """
        Establish the database connection.
        
        Raises:
            SQLConnectionError: If connection fails.
        """
        try:
            db_type, params = self._parse_connection_string()
            
            if db_type == 'sqlite':
                db_path = params['database']
                
                # Handle in-memory database
                if db_path == ':memory:':
                    self._connection = sqlite3.connect(':memory:')
                else:
                    # Ensure directory exists
                    db_dir = os.path.dirname(db_path)
                    if db_dir and not os.path.exists(db_dir):
                        os.makedirs(db_dir, exist_ok=True)
                    
                    self._connection = sqlite3.connect(db_path)
                
                # Enable foreign keys by default
                self._connection.execute("PRAGMA foreign_keys = ON")
                
                # Create cursor
                self._cursor = self._connection.cursor()
            else:
                raise SQLConnectionError(f"Unsupported database type: {db_type}")
                
        except sqlite3.Error as e:
            raise SQLConnectionError(f"Failed to connect to database: {e}")
    
    def set_row_factory(self, factory: str = 'tuple') -> None:
        """
        Set the row factory for result formatting.
        
        Args:
            factory: 'tuple' for tuples, 'dict' for dictionaries,
                     'row' for sqlite3.Row objects
        """
        self._row_factory = factory
        
        if self._connection:
            if factory == 'dict':
                self._connection.row_factory = sqlite3.Row
            elif factory == 'row':
                self._connection.row_factory = sqlite3.Row
            else:
                self._connection.row_factory = None
    
    def execute(self, query: str, params: Optional[Union[List, Tuple, Dict]] = None) -> 'SQLConnection':
        """
        Execute a SQL query with optional prepared statement parameters.
        
        Args:
            query: SQL query string with ? placeholders
            params: Parameters for prepared statement (list, tuple, or dict)
        
        Returns:
            Self for method chaining
        
        Raises:
            SQLQueryError: If query execution fails.
        """
        if not self._cursor:
            raise SQLQueryError("No active cursor. Connection may be closed.")
        
        try:
            # Clear last result
            self._last_result = None
            
            # Execute with parameters (prepared statement)
            if params is not None:
                if isinstance(params, dict):
                    # Named parameters - convert ? to :name format
                    self._cursor.execute(query, params)
                else:
                    # Positional parameters
                    self._cursor.execute(query, params)
            else:
                # Execute without parameters
                self._cursor.execute(query)
            
            # Fetch results for SELECT queries
            if query.strip().upper().startswith(('SELECT', 'PRAGMA', 'EXPLAIN')):
                self._last_result = self._cursor.fetchall()
            
            return self
            
        except sqlite3.Error as e:
            raise SQLQueryError(f"Query execution failed: {e}\nQuery: {query}\nParams: {params}")
    
    def executemany(self, query: str, params_list: List[Union[List, Tuple, Dict]]) -> 'SQLConnection':
        """
        Execute a SQL query multiple times with different parameters.
        
        Args:
            query: SQL query string
            params_list: List of parameter sets
        
        Returns:
            Self for method chaining
        
        Raises:
            SQLQueryError: If execution fails.
        """
        if not self._cursor:
            raise SQLQueryError("No active cursor. Connection may be closed.")
        
        try:
            self._last_result = None
            self._cursor.executemany(query, params_list)
            return self
        except sqlite3.Error as e:
            raise SQLQueryError(f"Batch execution failed: {e}\nQuery: {query}")
    
    def fetchall(self) -> List[Tuple]:
        """
        Fetch all results from the last executed query.
        
        Returns:
            List of result tuples, or empty list if no results.
        """
        if self._last_result is not None:
            if self._row_factory == 'dict' and self._last_result:
                # Convert to list of dicts
                return [dict(row) for row in self._last_result]
            return self._last_result
        return []
    
    def fetchone(self) -> Optional[Tuple]:
        """
        Fetch a single result from the last executed query.
        
        Returns:
            Single result tuple, or None if no results.
        """
        if self._last_result is not None and len(self._last_result) > 0:
            result = self._last_result[0]
            if self._row_factory == 'dict':
                return dict(result)
            return result
        return None
    
    def fetchmany(self, size: int = 1) -> List[Tuple]:
        """
        Fetch a specified number of results.
        
        Args:
            size: Number of results to fetch
        
        Returns:
            List of result tuples.
        """
        if self._last_result is not None:
            results = self._last_result[:size]
            if self._row_factory == 'dict':
                return [dict(row) for row in results]
            return results
        return []
    
    def commit(self) -> None:
        """
        Commit the current transaction.
        
        Raises:
            SQLQueryError: If commit fails.
        """
        if self._connection:
            try:
                self._connection.commit()
            except sqlite3.Error as e:
                raise SQLQueryError(f"Commit failed: {e}")
    
    def rollback(self) -> None:
        """
        Rollback the current transaction.
        
        Raises:
            SQLQueryError: If rollback fails.
        """
        if self._connection:
            try:
                self._connection.rollback()
            except sqlite3.Error as e:
                raise SQLQueryError(f"Rollback failed: {e}")
    
    def close(self) -> None:
        """
        Close the database connection.
        """
        if self._cursor:
            try:
                self._cursor.close()
            except:
                pass
            self._cursor = None
        
        if self._connection:
            try:
                self._connection.close()
            except:
                pass
            self._connection = None
    
    def is_connected(self) -> bool:
        """
        Check if the connection is active.
        
        Returns:
            True if connected, False otherwise.
        """
        return self._connection is not None
    
    def get_last_row_id(self) -> Optional[int]:
        """
        Get the last inserted row ID.
        
        Returns:
            Last row ID or None if no insert was made.
        """
        if self._cursor:
            return self._cursor.lastrowid
        return None
    
    def get_row_count(self) -> int:
        """
        Get the number of affected rows from the last operation.
        
        Returns:
            Number of affected rows.
        """
        if self._cursor:
            return self._cursor.rowcount
        return 0
    
    def get_table_names(self) -> List[str]:
        """
        Get a list of all table names in the database.
        
        Returns:
            List of table names.
        """
        self.execute(
            "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
        )
        results = self.fetchall()
        return [row[0] for row in results]
    
    def get_table_schema(self, table_name: str) -> List[Dict[str, Any]]:
        """
        Get the schema information for a table.
        
        Args:
            table_name: Name of the table
        
        Returns:
            List of column information dictionaries.
        """
        self.execute(f"PRAGMA table_info({table_name})")
        results = self.fetchall()
        
        schema = []
        for row in results:
            schema.append({
                'cid': row[0],
                'name': row[1],
                'type': row[2],
                'notnull': bool(row[3]),
                'default': row[4],
                'primary_key': bool(row[5])
            })
        return schema
    
    def __enter__(self) -> 'SQLConnection':
        """Context manager entry."""
        return self
    
    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        """Context manager exit - close connection."""
        if exc_type is not None:
            self.rollback()
        else:
            self.commit()
        self.close()
    
    def __del__(self) -> None:
        """Destructor - ensure connection is closed."""
        self.close()
    
    def __repr__(self) -> str:
        status = "connected" if self.is_connected() else "disconnected"
        return f"<SQLConnection {status}>"


# Module-level convenience functions

def connect(connection_string: str) -> SQLConnection:
    """
    Create a new database connection.
    
    Args:
        connection_string: Database connection string.
            Format: sqlite:///path/to/database.db
    
    Returns:
        SQLConnection instance
    
    Example:
        conn = connect("sqlite:///mydb.db")
        conn.execute("SELECT * FROM users")
        print(conn.fetchall())
        conn.close()
    """
    return SQLConnection(connection_string)


def execute(conn: SQLConnection, query: str, params: Optional[Union[List, Tuple, Dict]] = None) -> SQLConnection:
    """
    Execute a query on a connection.
    
    Args:
        conn: SQLConnection instance
        query: SQL query string
        params: Optional query parameters
    
    Returns:
        SQLConnection instance for chaining
    
    Example:
        execute(conn, "INSERT INTO users (name) VALUES (?)", ["John"])
        conn.commit()
    """
    return conn.execute(query, params)


def query(conn: SQLConnection, sql_str: str, params: Optional[Union[List, Tuple, Dict]] = None) -> List[Tuple]:
    """
    Execute a query and return all results.
    
    Args:
        conn: SQLConnection instance
        sql_str: SQL query string
        params: Optional query parameters
    
    Returns:
        List of result tuples
    
    Example:
        results = query(conn, "SELECT * FROM users WHERE age > ?", [18])
        for row in results:
            print(row)
    """
    conn.execute(sql_str, params)
    return conn.fetchall()


def transaction(conn: SQLConnection, queries: List[Union[str, Tuple[str, Optional[Union[List, Tuple, Dict]]]]]) -> bool:
    """
    Execute multiple queries in a transaction.
    
    Args:
        conn: SQLConnection instance
        queries: List of queries. Each query can be:
                 - A string (SQL query without parameters)
                 - A tuple (query_string, params)
    
    Returns:
        True if transaction succeeded, False otherwise
    
    Example:
        success = transaction(conn, [
            "INSERT INTO users (name) VALUES ('Alice')",
            ("INSERT INTO logs (action) VALUES (?)", ["user_created"]),
        ])
    """
    try:
        for q in queries:
            if isinstance(q, tuple):
                query_str, params = q
                conn.execute(query_str, params)
            else:
                conn.execute(q)
        
        conn.commit()
        return True
        
    except Exception as e:
        conn.rollback()
        raise SQLQueryError(f"Transaction failed, rolled back: {e}")


@contextmanager
def connection(connection_string: str):
    """
    Context manager for database connections.
    
    Args:
        connection_string: Database connection string
    
    Yields:
        SQLConnection instance
    
    Example:
        with connection("sqlite:///mydb.db") as conn:
            conn.execute("SELECT * FROM users")
            print(conn.fetchall())
    """
    conn = SQLConnection(connection_string)
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def create_table(conn: SQLConnection, table_name: str, columns: Dict[str, str], 
                 if_not_exists: bool = True) -> None:
    """
    Create a table with specified columns.
    
    Args:
        conn: SQLConnection instance
        table_name: Name of the table to create
        columns: Dictionary of column_name: column_definition
        if_not_exists: Add IF NOT EXISTS clause
    
    Example:
        create_table(conn, "users", {
            "id": "INTEGER PRIMARY KEY AUTOINCREMENT",
            "name": "TEXT NOT NULL",
            "email": "TEXT UNIQUE"
        })
    """
    exists_clause = "IF NOT EXISTS " if if_not_exists else ""
    cols_def = ", ".join([f"{name} {definition}" for name, definition in columns.items()])
    sql = f"CREATE TABLE {exists_clause}{table_name} ({cols_def})"
    conn.execute(sql)
    conn.commit()


def drop_table(conn: SQLConnection, table_name: str, if_exists: bool = True) -> None:
    """
    Drop a table from the database.
    
    Args:
        conn: SQLConnection instance
        table_name: Name of the table to drop
        if_exists: Add IF EXISTS clause
    """
    exists_clause = "IF EXISTS " if if_exists else ""
    sql = f"DROP TABLE {exists_clause}{table_name}"
    conn.execute(sql)
    conn.commit()


def insert(conn: SQLConnection, table_name: str, data: Dict[str, Any]) -> int:
    """
    Insert a row into a table.
    
    Args:
        conn: SQLConnection instance
        table_name: Name of the table
        data: Dictionary of column: value pairs
    
    Returns:
        The row ID of the inserted row
    
    Example:
        row_id = insert(conn, "users", {"name": "John", "email": "john@example.com"})
    """
    columns = ", ".join(data.keys())
    placeholders = ", ".join(["?" for _ in data])
    values = list(data.values())
    
    sql = f"INSERT INTO {table_name} ({columns}) VALUES ({placeholders})"
    conn.execute(sql, values)
    conn.commit()
    
    return conn.get_last_row_id()


def update(conn: SQLConnection, table_name: str, data: Dict[str, Any], 
           where: str, where_params: Optional[Union[List, Tuple]] = None) -> int:
    """
    Update rows in a table.
    
    Args:
        conn: SQLConnection instance
        table_name: Name of the table
        data: Dictionary of column: value pairs to update
        where: WHERE clause (without the WHERE keyword)
        where_params: Parameters for WHERE clause
    
    Returns:
        Number of rows affected
    
    Example:
        affected = update(conn, "users", {"name": "Jane"}, "id = ?", [1])
    """
    set_clause = ", ".join([f"{k} = ?" for k in data.keys()])
    sql = f"UPDATE {table_name} SET {set_clause} WHERE {where}"
    
    params = list(data.values())
    if where_params:
        params.extend(where_params)
    
    conn.execute(sql, params)
    conn.commit()
    
    return conn.get_row_count()


def delete(conn: SQLConnection, table_name: str, where: str, 
           where_params: Optional[Union[List, Tuple]] = None) -> int:
    """
    Delete rows from a table.
    
    Args:
        conn: SQLConnection instance
        table_name: Name of the table
        where: WHERE clause (without the WHERE keyword)
        where_params: Parameters for WHERE clause
    
    Returns:
        Number of rows affected
    
    Example:
        affected = delete(conn, "users", "id = ?", [1])
    """
    sql = f"DELETE FROM {table_name} WHERE {where}"
    
    if where_params:
        conn.execute(sql, list(where_params))
    else:
        conn.execute(sql)
    
    conn.commit()
    
    return conn.get_row_count()


# Export public API
__all__ = [
    'SQLConnection',
    'SQLConnectionError',
    'SQLQueryError',
    'connect',
    'execute',
    'query',
    'transaction',
    'connection',
    'create_table',
    'drop_table',
    'insert',
    'update',
    'delete',
]
