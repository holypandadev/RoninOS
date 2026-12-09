#pragma once
class Hub;
// Makes `hub` the Hub singleton of `import RoninHub.Core`. Call before loading Main.
void registerHub(Hub *hub);
