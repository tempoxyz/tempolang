/-
  gen0's tl0 output for tip20_core (src-tl/node/pc_lg_tip20_core.tl, with
  node/pc_lg.tl's word arithmetic) refines the tl-ledger ops it was generated
  from: transfer, mint, burn, approve, transfer_from, set_supply_cap and the
  dispatcher tlg_tip20_core_call, over the ledger semantics
  (Ledger.Semantics) and tl0's wp semantics (Tl0.WP), for every storage host
  that meets the get / put contracts (Gen0/Host.lean). Every invariant the
  spec's ops keep carries over to the dispatcher (Gen0/Carry.lean), supply
  conservation included. Gen0/T20N/ does the same for gen0's tip20_node
  module (src-tl/node/pc_lg_tip20_node.tl), and Gen0/Nonce, Gen0/FMN and
  Gen0/AK, Gen0/DEX for nonce, fee_manager_node, account_keychain and
  stablecoin_dex_node. lean/README.md
  has the statements and their assumptions.
-/
import Gen0.Src
import Gen0.Ast
import Gen0.Sx
import Gen0.Word
import Gen0.AddSub
import Gen0.Ops
import Gen0.Host
import Gen0.Transfer
import Gen0.Mint
import Gen0.Burn
import Gen0.TransferFrom
import Gen0.Approve
import Gen0.Call
import Gen0.Carry
import Gen0.T20N.Src
import Gen0.T20N.Views
import Gen0.T20N.Views2
import Gen0.T20N.Flags
import Gen0.T20N.Admin
import Gen0.T20N.Carry
import Gen0.Nonce.Src
import Gen0.Nonce.Carry
import Gen0.FMN.Src
import Gen0.FMN.Views
import Gen0.FMN.Setters
import Gen0.FMN.Amm
import Gen0.FMN.Journal
import Gen0.FMN.Carry
import Gen0.Loop
import Gen0.AK.Src
import Gen0.AK.Carry
import Gen0.DEX.Src
import Gen0.DEX.Carry
import Gen0.T403.Src
import Gen0.T403.Views
import Gen0.T403.Views2
import Gen0.T403.Compound
