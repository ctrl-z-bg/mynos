# captives.py: the thirteen's pictures for objects.txt (mynos-4zav.67):
# the youth the owner's (2026-12-17: a boy sitting, hugging his knees,
# drawn on a 16 x 23 grid, read cell by cell and inverted at the owner's
# word: his skin and tunic the ink, the drawing's lines the paper, its
# outline a black ring); the maiden a placeholder of mine, standing, her
# wrists bound, till the owner's: python3 art/captives.py >>
# objects.txt (after removing the old ones)
MAIDEN = [
    '......XXXX......', '....XX-X-XXX....', '...X-X-X-X--X...', '..X-XXXXXXXX-X..', '..XX-X----X-XX..', '..X-X------X-X..', '..XX-XX--XX-XX..', '..X-X------X-X..', '..XX---XX---XX..', '..X-X------X-X..', '.X-X-X-XX-X-X-X.', '.XX-X-X--X-X-XX.', '.X-X--XXXX--X-X.', '.XX-XX----XX-XX.', '..X-X------X-X..', '..XX--X--X--XX..', '...X--X--X--X...', '...X---XX---X...', '...X-XXXXXX-X...', '...XX-X--X-XX...', '...X-XXXXXX-X...', '..X-----X----X..', '..X----X-----X..', '..X-----X----X..', '.X---X-----X--X.', '.X---X------X-X.', '.X--X-------X-X.', 'X--X---------X-X', 'XXXXXXXXXXXXXXXX', '..X-X....X-X....', '..XXX....XXX....']
YOUTH = ['......----......', '....---XX---....', '...--XX---XX-...', '..-----XXX---...', '..-X-XX---X---..', '.---XX--X-XX--..', '.-XXX--XXXX--...', '..-X--XXX-XX-...', '.------XX-XXX-..', '.---XX-XXXXXX-..', '..---XXXXX--X-..', '....---XXX-X-...', '...--XX-XXX-....', '..--XXXX-----...', '..-XX--X--XXX-..', '.-XX-XX-X--XX--.', '.-X--XXXXXX-XX-.', '.--XX-XXXXX-XX-.', '--XX-X-----X--..', '-XX-XX-XXX-XX-..', '-X-XX---XX--X--.', '--XX--.-XXX-XXX-', '.-----.---------']
print('; the captives (art/captives.py): a maiden, a youth')
for name, g in (('maiden', MAIDEN), ('youth', YOUTH)):
    print('object %s foot 14 base 6' % name)
    for r in g: print(r)
    print()
