# sr-h2h: count the storage nodes each SparseStateTrie::prune frees (reth discards the count).
p='crates/trie/sparse/src/state.rs'; s=open(p).read()
a="                    if !root_epoch.should_prune(prune_before) {\n                        revealed.prune(prune_before);\n                    }"
assert a in s
s=s.replace(a,"                    if !root_epoch.should_prune(prune_before) {\n                        H2H_STORAGE_NODES_PRUNED.fetch_add(revealed.prune(prune_before), core::sync::atomic::Ordering::Relaxed);\n                    }",1)
b="            account_nodes_pruned,\n            storage_tries_evicted,"
assert b in s
s=s.replace(b,"            account_nodes_pruned,\n            storage_nodes_pruned = H2H_STORAGE_NODES_PRUNED.swap(0, core::sync::atomic::Ordering::Relaxed),\n            storage_tries_evicted,",1)
c="/// The fields of [`SparseStateTrie`] related to storage tries."
assert c in s
s=s.replace(c,"#[cfg(feature = \"std\")]\nstatic H2H_STORAGE_NODES_PRUNED: core::sync::atomic::AtomicUsize = core::sync::atomic::AtomicUsize::new(0);\n\n"+c,1)
open(p,'w').write(s)
