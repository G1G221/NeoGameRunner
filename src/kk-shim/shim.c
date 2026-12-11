/* Takes the place of libMoltenVK.dylib in a CrossOver tree.
 * CrossOver loads that file directly, so VK_DRIVER_FILES alone does nothing.
 * This library re-exports the Vulkan loader (libvulkan_loader.1.dylib next to it) and points the loader at KosmicKrisp,
 * unless VK_DRIVER_FILES or VK_ICD_FILENAMES is already set. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
__attribute__((constructor(101))) static void kk_shim_init(void)
{
   if (getenv("VK_DRIVER_FILES") || getenv("VK_ICD_FILENAMES"))
      return;
   const char *neo = getenv("NEO_HOME"), *home = getenv("HOME");
   char path[4096];
   if (neo && *neo)
      snprintf(path, sizeof(path), "%s/kosmickrisp/kosmickrisp_icd.json", neo);
   else if (home)
      snprintf(path, sizeof(path), "%s/Library/Application Support/NeoGameRunner/kosmickrisp/kosmickrisp_icd.json", home);
   else
      return;
   if (access(path, R_OK) == 0)
      setenv("VK_DRIVER_FILES", path, 1);
}
