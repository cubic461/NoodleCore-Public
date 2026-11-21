// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Tree Module - NoodleCore Standard Library
// Tree data structure implementation

// TreeNode structure
struct TreeNode {
    data: i64
    children: [TreeNode*]
    parent: TreeNode*
}

// Create a new tree node
fn tree_create(data: i64): TreeNode* {
    let node: TreeNode* = gc_alloc(24)
    node.data = data
    node.children = array_create(4)
    node.parent = null
    return node
}

// Insert a child node
fn tree_insert(parent: TreeNode*, child: TreeNode*): TreeNode* {
    child.parent = parent
    array_push(parent.children, child)
    return child
}

// Search for a node (DFS)
fn tree_search(tree: TreeNode*, value: i64): TreeNode* {
    if tree == null {
        return null
    }
    
    if tree.data == value {
        return tree
    }
    
    let i: i64 = 0
    while i < array_len(tree.children) {
        let result: TreeNode* = tree_search(tree.children[i], value)
        if result != null {
            return result
        }
        i = i + 1
    }
    
    return null
}

// Get depth of node (distance from root)
fn tree_depth(node: TreeNode*): i64 {
    if node == null {
        return -1
    }
    
    let depth: i64 = 0
    let current: TreeNode* = node.parent
    while current != null {
        depth = depth + 1
        current = current.parent
    }
    
    return depth
}

// Get height of node (max distance to leaf)
fn tree_height(node: TreeNode*): i64 {
    if node == null {
        return -1
    }
    
    if array_len(node.children) == 0 {
        return 0
    }
    
    let max_height: i64 = 0
    let i: i64 = 0
    while i < array_len(node.children) {
        let h: i64 = tree_height(node.children[i])
        if h > max_height {
            max_height = h
        }
        i = i + 1
    }
    
    return 1 + max_height
}

// Count total nodes
fn tree_size(tree: TreeNode*): i64 {
    if tree == null {
        return 0
    }
    
    let count: i64 = 1
    let i: i64 = 0
    while i < array_len(tree.children) {
        count = count + tree_size(tree.children[i])
        i = i + 1
    }
    
    return count
}

// Pre-order traversal
fn tree_traverse_pre(tree: TreeNode*, fn: fn(TreeNode*)): void {
    if tree == null {
        return
    }
    
    fn(tree)
    
    let i: i64 = 0
    while i < array_len(tree.children) {
        tree_traverse_pre(tree.children[i], fn)
        i = i + 1
    }
}

// Post-order traversal
fn tree_traverse_post(tree: TreeNode*, fn: fn(TreeNode*)): void {
    if tree == null {
        return
    }
    
    let i: i64 = 0
    while i < array_len(tree.children) {
        tree_traverse_post(tree.children[i], fn)
        i = i + 1
    }
    
    fn(tree)
}

// Level-order traversal (BFS)
fn tree_traverse_level(tree: TreeNode*, fn: fn(TreeNode*)): void {
    if tree == null {
        return
    }
    
    let queue: [TreeNode*] = array_create(16)
    array_push(queue, tree)
    
    while array_len(queue) > 0 {
        let current: TreeNode* = queue[0]
        array_remove(queue, 0)
        fn(current)
        
        let i: i64 = 0
        while i < array_len(current.children) {
            array_push(queue, current.children[i])
            i = i + 1
        }
    }
}

// Test
fn main(): i64 {
    let root: TreeNode* = tree_create(1)
    
    let child1: TreeNode* = tree_create(2)
    let child2: TreeNode* = tree_create(3)
    tree_insert(root, child1)
    tree_insert(root, child2)
    
    let grand1: TreeNode* = tree_create(4)
    let grand2: TreeNode* = tree_create(5)
    tree_insert(child1, grand1)
    tree_insert(child1, grand2)
    
    printf("Tree size: %lld\n", tree_size(root))
    printf("Tree height: %lld\n", tree_height(root))
    printf("Found node 4: %p\n", tree_search(root, 4))
    
    return 0
}
