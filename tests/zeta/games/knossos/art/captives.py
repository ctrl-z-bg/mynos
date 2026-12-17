# captives.py: the thirteen's pictures for objects.txt (mynos-4zav.67):
# the youth the owner's (2026-12-17: a boy sitting, hugging his knees,
# drawn on a 16 x 23 grid, read cell by cell and inverted at the owner's
# word: his skin and tunic the ink, the drawing's lines the paper, its
# outline a black ring); the maiden the owner's too (her profile, her
# hair down her back, her arms crossed, her long dress: on a 14 x 29 grid
# of 50-pixel blocks, read cell by cell, her face then mended at the
# owner's word: a nose a pixel out from its edge, a pixel for the mouth,
# the edge's bottom pixel gone for the chin; inverted as the youth): python3 art/captives.py >>
# objects.txt (after removing the old ones)
MAIDEN = ['.......-----....', '.....---XXX--...', '....--XX---X--..', '...--X---XXXX-..', '...-X----X--X-..', '...-X----XX-X-..', '....--X--XXXXX-.', '...----XXXXX--..', '...--X--XXXXX...', '..--X---XX---...', '..-X-----X---...', '...---XX-X-X-...', '...--XXXX--XX-..', '..--XX----XX---.', '..--X--X-XX--X-.', '...----XXX--X--.', '....---XXX--X-..', '....--X-X--X--..', '....-XX---XX-...', '....-XX--X-X-...', '...-XX--XX-X-...', '...----XXX-XX-..', '..--XXXX-X-XX-..', '.--XXXX-XX-X--..', '.-XXXX-XXX-X-...', '.-XXX-XXX--X--..', '.-X--XXX-XXX--..', '.---XX---XXXX-..', '..------------..']
YOUTH = ['......----......', '....---XX---....', '...--XX---XX-...', '..-----XXX---...', '..-X-XX---X---..', '.---XX--X-XX--..', '.-XXX--XXXX--...', '..-X--XXX-XX-...', '.------XX-XXX-..', '.---XX-XXXXXX-..', '..---XXXXX--X-..', '....---XXX-X-...', '...--XX-XXX-....', '..--XXXX-----...', '..-XX--X--XXX-..', '.-XX-XX-X--XX--.', '.-X--XXXXXX-XX-.', '.--XX-XXXXX-XX-.', '--XX-X-----X--..', '-XX-XX-XXX-XX-..', '-X-XX---XX--X--.', '--XX--.-XXX-XXX-', '.-----.---------']
print('; the captives (art/captives.py): a maiden, a youth')
for name, g in (('maiden', MAIDEN), ('youth', YOUTH)):
    print('object %s foot 14 base 6' % name)
    for r in g: print(r)
    print()
