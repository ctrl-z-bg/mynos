# captives.py: the thirteen's pictures for objects.txt (mynos-4zav.67):
# a maiden of Athens and a youth, standing, their wrists bound before
# them; outlined as Theseus is, the youth a head shorter. Drawn for the
# game (not from the owner's close-ups): python3 art/captives.py >>
# objects.txt (after removing the old ones)
MAIDEN = [
    '......XXXX......', '....XX-X-XXX....', '...X-X-X-X--X...', '..X-XXXXXXXX-X..', '..XX-X----X-XX..', '..X-X------X-X..', '..XX-XX--XX-XX..', '..X-X------X-X..', '..XX---XX---XX..', '..X-X------X-X..', '.X-X-X-XX-X-X-X.', '.XX-X-X--X-X-XX.', '.X-X--XXXX--X-X.', '.XX-XX----XX-XX.', '..X-X------X-X..', '..XX--X--X--XX..', '...X--X--X--X...', '...X---XX---X...', '...X-XXXXXX-X...', '...XX-X--X-XX...', '...X-XXXXXX-X...', '..X-----X----X..', '..X----X-----X..', '..X-----X----X..', '.X---X-----X--X.', '.X---X------X-X.', '.X--X-------X-X.', 'X--X---------X-X', 'XXXXXXXXXXXXXXXX', '..X-X....X-X....', '..XXX....XXX....']
YOUTH = ['....XXXXXXXX....', '...X-X-XX-X-X...', '..X-X-X--X-X-X..', '..XXXXXXXXXXXX..', '..X-X------X-X..', '...X-XX--XX-X...', '...X--------X...', '...X---XX---X...', '...X--------X...', '....X-XXXX-X....', '.....X----X.....', '...XXXX--XXXX...', '..X---XXXX---X..', '..X-X------X-X..', '..X-X------X-X..', '..X-X-X--X-X-X..', '..XX--XXXX--XX..', '...X-X-XX-X-X...', '...X--XXXX--X...', '...X----X---X...', '...XXXXXXXXXX...', '....X-X..X-X....', '....X-X..X-X....', '....X-X..X-X....', '....X-X..X-X....', '...XX-X..X-XX...', '...XXXX..XXXX...']
print('; the captives (art/captives.py): a maiden, a youth')
for name, g in (('maiden', MAIDEN), ('youth', YOUTH)):
    print('object %s foot 14 base 6' % name)
    for r in g: print(r)
    print()
