using Tools.Common.Loaders;
using Tools.Common.Models;
using Xunit;

namespace Tools.Common.Test
{
    public class TestCmdletMetadata
    {
        [Fact]
        [Trait(Category.AcceptanceType, Category.CheckIn)]
        public void RemovingAPropertyAndItsTypeFromTheDefaultSetIsAChange()
        {
            var oldType = new TypeMetadata { Name = "Item" };
            oldType.Properties.Add("Settings", "ItemSettings");
            var newType = new TypeMetadata { Name = "Item" };

            var savedModule = CmdletLoader.ModuleMetadata;
            try
            {
                // Cmdlet diff uses the new module's types, which no longer include ItemSettings.
                CmdletLoader.ModuleMetadata = new ModuleMetadata();
                CmdletLoader.ModuleMetadata.TypeDictionary.Add(newType.Name, newType);
                Assert.False(CreateCmdlet(oldType).Equals(CreateCmdlet(newType)));
            }
            finally
            {
                CmdletLoader.ModuleMetadata = savedModule;
            }
        }

        private static CmdletMetadata CreateCmdlet(TypeMetadata type)
        {
            var input = new ParameterMetadata { Name = "InputObject", Type = type };
            var set = new ParameterSetMetadata { Name = "ByObject" };
            set.Parameters.Add(new Parameter { ParameterMetadata = input });
            return new CmdletMetadata
            {
                VerbName = "Set",
                NounName = "Item",
                DefaultParameterSetName = set.Name,
                Parameters = { input },
                ParameterSets = { set }
            };
        }
    }
}
