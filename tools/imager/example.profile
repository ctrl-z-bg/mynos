# A MyNOS Imager profile (doc/guides/imager.md): what a card holds.
# No secret is written here: a secret is the name of the host file that
# holds it, read when the card is written.
#
#   tools/mynos-imager.sh tools/imager/example.profile /dev/sdX
machine pi400
name study
keymap it
# the Wi-Fi: its name here, the passphrase from a file (its first line);
# or wifi-env FILE, a wifi.env as MyNOS writes it (SSID=, PASSPHRASE=)
wifi-ssid MyNetwork
wifi-passphrase ~/.config/mynos/wifi-passphrase
# the language models' profiles (llm.env.example) and Telegram's token
#llm ~/Projects/mynos/llm.env
#telegram ~/.config/mynos/telegram.env
# who may log in by ssh (nettools' sshd), and the machine's own host key
ssh-key ~/.ssh/id_ed25519.pub
#ssh-host-key ~/.config/mynos/study_host_ed25519_key
package nettools ariadne
service on sshd
#ntp ntp1.inrim.it
#host 192.168.1.10 nas
#file ~/notes/todo.txt /home/user/todo.txt
size 4096
filesystem fat
verbose no
