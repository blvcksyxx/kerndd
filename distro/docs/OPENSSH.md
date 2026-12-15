# OpenSSH service

The installed system includes the pinned OpenSSH client, server, key generator,
SCP and SFTP tools. The minimal Live image does not include these binaries.
The server is not enabled on a fresh installation and accepts public-key
authentication only. Root login and empty passwords are disabled.

Add an administrator's public key to the user's
`~/.ssh/authorized_keys`, then use these root commands:

```sh
/etc/init.d/sshd start
/etc/init.d/sshd status
/etc/init.d/sshd stop
/etc/init.d/sshd enable
/etc/init.d/sshd disable
```

`enable` creates `/etc/sshd.enabled` so the existing `rcS` boot script starts
the daemon. `disable` removes that setting and does not terminate a currently
running daemon. First start generates unique host keys under `/etc/ssh`; those
keys persist on the installed ext4 root and are not stored in the ISO. No SSH
daemon is started in Live or Rescue mode.

QEMU SSH tests use only isolated user-mode networking with host forwarding;
they do not bridge the guest onto a physical network.
