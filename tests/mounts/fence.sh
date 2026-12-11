# doc/guides/agent-fence.md's step 2, run in a fence by the suite (lane
# b): a folder asked for (bind, a person says yes: approve), then read
bind -r /home/user/docs /home/user/docs
cat "/home/user/docs/A long file name.txt"
echo fence-$?
