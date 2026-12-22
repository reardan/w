# Per-target socket ABI values for lib/net.w (plan 11 phase 2 darwin
# socket audit, issue #200): the parts of the BSD socket interface that
# Linux and Darwin define differently. lib/net.w imports this module
# through the reserved __arch__ path segment, so one import line binds
# the right values for whichever target is being compiled.
#
# The Winsock layer keeps the Linux numbering at its boundary, so the
# values are lib/socket_abi_linux.w's.
import lib.socket_abi_linux
import lib.__arch__.sockets
