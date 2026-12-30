// ----------------------------------------------------------------------------------
//
// Copyright Microsoft Corporation
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ----------------------------------------------------------------------------------

using Microsoft.Azure.Batch.Common;
using Microsoft.WindowsAzure.Commands.ScenarioTest;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using Xunit;
using PowerShellInstance = System.Management.Automation.PowerShell;

namespace Microsoft.Azure.Commands.Batch.Test
{
    /// <summary>
    /// The Batch API deprecated the RetainedData option (a newer API version removes it), so the four cmdlets that took it
    /// accept only Requeue, Terminate and TaskCompletion.
    /// </summary>
    public class RetainedDataTests
    {
        public static IEnumerable<object[]> Parameters => new List<object[]>
        {
            new object[] { typeof(RemoveBatchComputeNodeCommand), "Remove-AzBatchComputeNode", "DeallocationOption", ComputeNodeDeallocationOption.RetainedData, new[] { "PoolId", "pool1", "Ids", "node1" } },
            new object[] { typeof(ResetBatchComputeNodeCommand), "Reset-AzBatchComputeNode", "ReimageOption", ComputeNodeReimageOption.RetainedData, new[] { "PoolId", "pool1", "Id", "node1" } },
            new object[] { typeof(RestartBatchComputeNodeCommand), "Restart-AzBatchComputeNode", "RebootOption", ComputeNodeRebootOption.RetainedData, new[] { "PoolId", "pool1", "Id", "node1" } },
            new object[] { typeof(StartBatchPoolResizeCommand), "Start-AzBatchPoolResize", "ComputeNodeDeallocationOption", ComputeNodeDeallocationOption.RetainedData, new[] { "Id", "pool1" } },
        };

        [Theory]
        [Trait(Category.AcceptanceType, Category.CheckIn)]
        [MemberData(nameof(Parameters))]
        public void OnlyRequeueTerminateAndTaskCompletionAreAccepted(Type cmdletType, string cmdletName, string parameterName, object retainedData, string[] ids)
        {
            PropertyInfo parameter = cmdletType.GetProperty(parameterName);
            ValidateSetAttribute validateSet = parameter.GetCustomAttribute<ValidateSetAttribute>();
            Assert.NotNull(validateSet);
            Assert.Equal(new[] { "Requeue", "Terminate", "TaskCompletion" }, validateSet.ValidValues);

            // Every other value of the enum is still accepted.
            Type enumType = Nullable.GetUnderlyingType(parameter.PropertyType);
            Assert.Equal(Enum.GetNames(enumType).Where(name => name != "RetainedData").OrderBy(n => n), validateSet.ValidValues.OrderBy(n => n));

            // PowerShell rejects RetainedData while binding the parameters, before the cmdlet runs.
            InitialSessionState state = InitialSessionState.CreateDefault2();
            state.Commands.Add(new SessionStateCmdletEntry(cmdletName, cmdletType, null));
            using (PowerShellInstance powershell = PowerShellInstance.Create(state))
            {
                powershell.AddCommand(cmdletName);
                for (int i = 0; i < ids.Length; i += 2)
                {
                    powershell.AddParameter(ids[i], ids[i + 1]);
                }

                powershell.AddParameter(parameterName, retainedData).AddParameter("BatchContext", BatchTestHelpers.CreateBatchContextWithKeys());

                ParameterBindingException error = Assert.ThrowsAny<ParameterBindingException>(() => { powershell.Invoke(); });
                Assert.Contains(parameterName, error.Message);
                Assert.Contains("RetainedData", error.Message);
            }
        }

        [Fact]
        [Trait(Category.AcceptanceType, Category.CheckIn)]
        public void RemoveBatchComputeNodeStillAcceptsNull()
        {
            InitialSessionState state = InitialSessionState.CreateDefault2();
            state.Commands.Add(new SessionStateCmdletEntry("Remove-AzBatchComputeNode", typeof(RemoveBatchComputeNodeCommand), null));
            using (PowerShellInstance powershell = PowerShellInstance.Create(state))
            {
                // Without -Ids the cmdlet can't run. PowerShell checks $null before it looks for missing parameters.
                powershell.AddCommand("Remove-AzBatchComputeNode").AddParameter("PoolId", "pool1").AddParameter("DeallocationOption", null);

                ParameterBindingException error = Assert.ThrowsAny<ParameterBindingException>(() => { powershell.Invoke(); });
                Assert.Equal("MissingMandatoryParameter", error.ErrorId);
            }
        }
    }
}
