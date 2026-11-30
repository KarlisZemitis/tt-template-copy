<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

Space Run is a small arcade game drawn straight to a VGA monitor (640x480 @ 60 Hz).

You see a spaceship from behind, flying toward the centre of the screen. The ship itself never moves forward. Instead, stars stream outward from the centre and speed up toward the edges, which makes it look like you are flying through space. An asteroid appears at the vanishing point, grows as it comes closer and flies at the ship. Steer left and right to dodge it.

You have 3 lives, shown as green squares in the top-left corner.
When an asteroid hits you, you lose a life and the ship blinks for a moment.
After the last life the ship turns red (game over). Wait a second, then press left or right to play again.
There is no frame buffer. Everything is calculated live for each pixel as the beam scans the screen:

Stars: the screen is folded into one quarter and cut into 16x16 cells. A hash of each cell decides whether it holds a star, and the star's position inside the cell slides outward over time. Stars in outer cells move faster.
Asteroid: its position grows by 1/16 of itself each frame. That gives a perspective effect without any multipliers.
Ship: drawn from simple shapes (fuselage, canopy, wings, engines) in small local coordinates, with light coming from the top-left.

## How to test

Connect a TinyVGA PMOD to the output pins and plug in a VGA monitor.
Set the clock to 25.175 MHz (25 MHz also works on most monitors) and reset the design.
Connect two push-buttons: ui_in[0] = steer left, ui_in[1] = steer right. The DIP switches also work, but are awkward to play with.
Dodge the asteroids. Each hit costs a life. After game over, press left or right to restart.

## External hardware

TinyVGA PMOD on the output pins, and a VGA monitor
Two push-buttons on ui_in[0] and ui_in[1]
