@echo off
rem DSH 远程会话中让 gpg 在终端内询问口令，而不是弹出无法操作的桌面 pinentry
if not defined GPG_LOOPBACK_PROGRAM set "GPG_LOOPBACK_PROGRAM=gpg"
"%GPG_LOOPBACK_PROGRAM%" --pinentry-mode loopback %*
